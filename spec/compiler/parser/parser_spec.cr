require "../../support/syntax"

private def regex(string, options = RegexOptions::None)
  string = StringLiteral.new(string) if string.is_a?(String)
  RegexLiteral.new(string, options)
end

private def command(string)
  string = StringLiteral.new(string) if string.is_a?(String)
  Call.new("`", string)
end

private def string_array(*args)
  ary = [] of ASTNode
  ary.concat(args)
  ary.array_of(Iyi::Path.global("String"))
end

private def symbol_array(*args)
  ary = [] of ASTNode
  ary.concat(args)
  ary.array_of(Iyi::Path.global("Symbol"))
end

private def it_parses(string, expected_node, file = __FILE__, line = __LINE__, *, focus : Bool = false)
  it "parses #{string.dump}", file, line, focus: focus do
    parser = Parser.new(string)
    parser.filename = "/foo/bar/baz.cr"
    node = parser.parse

    # If it's an Array, map it all to ASTNode (the array might be of a
    # union that's not exactly ASTNode). Not having to write `[...] of ASTNode`
    # simplifies testing a bit.
    local_expected_node = expected_node
    if local_expected_node.is_a?(Array)
      local_expected_node = local_expected_node.map(&.as(ASTNode))
    end

    node.should eq(Expressions.from(local_expected_node))
  end
end

private def it_parses_literal(literal, expectations, *, file = __FILE__, line = __LINE__)
  # For percent literals, add additional variants. But allow them to be overridden with different expectations.
  expectations.dup.each do |delimiter, expected_node|
    if delimiter.starts_with?("%")
      expectations.put_if_absent("#{delimiter[..-2]}{", expected_node)
      expectations.put_if_absent("#{delimiter[..-2]}|", expected_node)
    end
  end
  expectations.each do |delimiter, expected_node|
    end_delimiter = case delimiter[-1]
                    when '[' then ']'
                    when '{' then '}'
                    when '(' then ')'
                    else
                      delimiter[-1]
                    end
    source = "#{delimiter}#{literal}#{end_delimiter}"
    if expected_node.is_a?(String)
      assert_syntax_error source, expected_node, metafile: file, metaline: line
    else
      it_parses source, expected_node, file: file, line: line
    end
  end
end

private def location_to_index(string, location)
  index = 0
  (location.line_number - 1).times do
    index = string.index!('\n', index) + 1
  end
  index + location.column_number - 1
end

private def source_between(string, loc, end_loc)
  beginning = location_to_index(string, loc.not_nil!)
  ending = location_to_index(string, end_loc.not_nil!)
  string[beginning..ending]
end

private def node_source(string, node)
  source_between(string, node.location, node.end_location)
end

private def assert_end_location(source, line_number = 1, column_number = source.size, file = __FILE__, line = __LINE__, *, focus : Bool = false)
  it "gets corrects end location for #{source.inspect}", file, line, focus: focus do
    string = "#{source}; 1"
    parser = Parser.new(string)
    node = parser.parse.as(Expressions).expressions[0]
    node_source(string, node).should eq(source)
    end_loc = node.end_location.should_not be_nil
    end_loc.line_number.should eq(line_number)
    end_loc.column_number.should eq(column_number)
  end
end

private def assert_location(node : ASTNode, start_line_number : Int32, end_line_number : Int32) : Nil
  location = node.location.should_not be_nil
  location.line_number.should eq start_line_number
  location = node.end_location.should_not be_nil
  location.line_number.should eq end_line_number
end

module Iyi
  describe "Parser" do
    it_parses "nil", NilLiteral.new

    it_parses "true", true.bool
    it_parses "false", false.bool

    it_parses "1", 1.int32
    it_parses "+1", 1.int32
    it_parses "-1", -1.int32

    it_parses "1_i64", 1.int64
    it_parses "+1_i64", 1.int64
    it_parses "-1_i64", -1.int64

    it_parses "1_u128", 1.uint128
    it_parses "1_i128", 1.int128

    it_parses "1.0", 1.0.float64
    it_parses "+1.0", 1.0.float64
    it_parses "-1.0", -1.0.float64

    it_parses "1.0_f32", "1.0".float32
    it_parses "+1.0_f32", "+1.0".float32
    it_parses "-1.0_f32", "-1.0".float32

    it_parses "2.3_f32", 2.3.float32

    it_parses "'a'", CharLiteral.new('a')

    it_parses %("foo"), "foo".string
    it_parses %(""), "".string
    it_parses %("hello \\\n     world"), "hello world".string
    it_parses %("hello \\\r\n     world"), "hello world".string

    it_parses %(%Q{hello \\n world}), "hello \n world".string
    it_parses %(%q{hello \\n world}), "hello \\n world".string
    it_parses %(%q{hello \#{foo} world}), "hello \#{foo} world".string

    it_parses %(macro foo\n%q(%t{})\nend), Macro.new("foo", body: Expressions.from(["%q(%t".macro_literal, "{})\n".macro_literal] of ASTNode))
    it_parses %(macro foo\n%(%t{})\nend), Macro.new("foo", body: Expressions.from(["%(%t".macro_literal, "{})\n".macro_literal] of ASTNode))
    it_parses %(macro foo\n%q(%t{)\nend), Macro.new("foo", body: Expressions.from(["%q(%t".macro_literal, "{)\n".macro_literal] of ASTNode))
    it_parses %(macro foo\n%(%t{)\nend), Macro.new("foo", body: Expressions.from(["%(%t".macro_literal, "{)\n".macro_literal] of ASTNode))

    it_parses %({% begin %}\n%q(%t{})\n{% end %}), MacroIf.new(true.bool, Expressions.from(["\n%q(%t".macro_literal, "{})\n".macro_literal] of ASTNode))
    it_parses %({% begin %}\n%(%t{})\n{% end %}), MacroIf.new(true.bool, Expressions.from(["\n%(%t".macro_literal, "{})\n".macro_literal] of ASTNode))
    it_parses %({% begin %}\n%q(%t{)\n{% end %}), MacroIf.new(true.bool, Expressions.from(["\n%q(%t".macro_literal, "{)\n".macro_literal] of ASTNode))
    it_parses %({% begin %}\n%(%t{)\n{% end %}), MacroIf.new(true.bool, Expressions.from(["\n%(%t".macro_literal, "{)\n".macro_literal] of ASTNode))
    it_parses %({% begin %}\n%(\#{%foo})\n{% end %}), MacroIf.new(true.bool, Expressions.from(["\n%(\#{".macro_literal, MacroVar.new("foo"), "})\n".macro_literal] of ASTNode))

    it_parses ":foo", "foo".symbol
    it_parses ":foo!", "foo!".symbol
    it_parses ":foo?", "foo?".symbol
    it_parses ":\"foo\"", "foo".symbol
    it_parses ":かたな", "かたな".symbol
    it_parses ":+", "+".symbol
    it_parses ":-", "-".symbol
    it_parses ":*", "*".symbol
    it_parses ":/", "/".symbol
    it_parses ":==", "==".symbol
    it_parses ":<", "<".symbol
    it_parses ":<=", "<=".symbol
    it_parses ":>", ">".symbol
    it_parses ":>=", ">=".symbol
    it_parses ":!", "!".symbol
    it_parses ":!=", "!=".symbol
    it_parses ":=~", "=~".symbol
    it_parses ":!~", "!~".symbol
    it_parses ":&", "&".symbol
    it_parses ":|", "|".symbol
    it_parses ":^", "^".symbol
    it_parses ":~", "~".symbol
    it_parses ":**", "**".symbol
    it_parses ":&**", "&**".symbol
    it_parses ":>>", ">>".symbol
    it_parses ":<<", "<<".symbol
    it_parses ":%", "%".symbol
    it_parses ":[]", "[]".symbol
    it_parses ":[]?", "[]?".symbol
    it_parses ":[]=", "[]=".symbol
    it_parses ":<=>", "<=>".symbol
    it_parses ":===", "===".symbol
    it_parses ":[]=", "[]=".symbol
    it_parses ":[]?", "[]?".symbol
    it_parses %(:"\\\\foo"), "\\foo".symbol
    it_parses %(:"\\"foo"), "\"foo".symbol
    it_parses %(:"\\"foo\\""), "\"foo\"".symbol
    it_parses %(:"\\a\\b\\n\\r\\t\\v\\f\\e"), "\a\b\n\r\t\v\f\e".symbol
    it_parses %(:"\\u{61}"), "a".symbol
    it_parses %(:""), "".symbol

    it_parses "[1, 2]", ([1.int32, 2.int32] of ASTNode).array
    it_parses "[\n1, 2]", ([1.int32, 2.int32] of ASTNode).array
    it_parses "[1,\n 2,]", ([1.int32, 2.int32] of ASTNode).array

    it_parses "1 + 2", Call.new(1.int32, "+", 2.int32)
    it_parses "1 +\n2", Call.new(1.int32, "+", 2.int32)
    it_parses "1 +2", Call.new(1.int32, "+", 2.int32)
    it_parses "1 -2", Call.new(1.int32, "-", 2.int32)
    it_parses "1 +2.0", Call.new(1.int32, "+", 2.float64)
    it_parses "1 -2.0", Call.new(1.int32, "-", 2.float64)
    it_parses "1 +2_i64", Call.new(1.int32, "+", 2.int64)
    it_parses "1 -2_i64", Call.new(1.int32, "-", 2.int64)
    it_parses "1\n+2", [1.int32, 2.int32] of ASTNode
    it_parses "1;+2", [1.int32, 2.int32] of ASTNode
    it_parses "1 - 2", Call.new(1.int32, "-", 2.int32)
    it_parses "1 -\n2", Call.new(1.int32, "-", 2.int32)
    it_parses "1\n-2", [1.int32, -2.int32] of ASTNode
    it_parses "1;-2", [1.int32, -2.int32] of ASTNode
    it_parses "1 * 2", Call.new(1.int32, "*", 2.int32)
    it_parses "1 * -2", Call.new(1.int32, "*", -2.int32)
    it_parses "2 * 3 + 4 * 5", Call.new(Call.new(2.int32, "*", 3.int32), "+", Call.new(4.int32, "*", 5.int32))
    it_parses "1 / 2", Call.new(1.int32, "/", 2.int32)
    it_parses "1 / -2", Call.new(1.int32, "/", -2.int32)
    it_parses "2 / 3 + 4 / 5", Call.new(Call.new(2.int32, "/", 3.int32), "+", Call.new(4.int32, "/", 5.int32))
    it_parses "2 * (3 + 4)", Call.new(2.int32, "*", Expressions.new([Call.new(3.int32, "+", 4.int32)] of ASTNode))
    it_parses "a = 1; b = 2; c = 3; a-b-c", Expressions.new([
      Assign.new("a".var, 1.int32),
      Assign.new("b".var, 2.int32),
      Assign.new("c".var, 3.int32),
      Call.new(Call.new("a".var, "-", "b".var), "-", "c".var),
    ])
    it_parses "a = 1; b = 2; c = 3; a-b -c", Expressions.new([
      Assign.new("a".var, 1.int32),
      Assign.new("b".var, 2.int32),
      Assign.new("c".var, 3.int32),
      Call.new(Call.new("a".var, "-", "b".var), "-", "c".var),
    ])
    it_parses "1/2", Call.new(1.int32, "/", [2.int32] of ASTNode)
    it_parses "1 + /foo/", Call.new(1.int32, "+", regex("foo"))
    it_parses "1+0", Call.new(1.int32, "+", 0.int32)
    it_parses "a = 1; a /b", [Assign.new("a".var, 1.int32), Call.new("a".var, "/", "b".call)]
    it_parses "a = 1; a/b", [Assign.new("a".var, 1.int32), Call.new("a".var, "/", "b".call)]
    it_parses "a = 1; (a)/b", [Assign.new("a".var, 1.int32), Call.new(Expressions.new(["a".var] of ASTNode), "/", "b".call)]
    it_parses "_ = 1", Assign.new(Underscore.new, 1.int32)
    it_parses "@foo/2", Call.new("@foo".instance_var, "/", 2.int32)
    it_parses "@@foo/2", Call.new("@@foo".class_var, "/", 2.int32)
    it_parses "self/2", Call.new("self".var, "/", 2.int32)
    it_parses "self//2", Call.new("self".var, "//", 2.int32)
    it_parses "nil/2", Call.new(NilLiteral.new, "/", 2.int32)
    it_parses "true/2", Call.new(true.bool, "/", 2.int32)
    it_parses "false/2", Call.new(false.bool, "/", 2.int32)
    it_parses "super/2", Call.new("super".call, "/", 2.int32)
    it_parses "previous_def/2", Call.new("previous_def".call, "/", 2.int32)
    it_parses "1+2*3", Call.new(1.int32, "+", Call.new(2.int32, "*", 3.int32))
    it_parses "foo[] /2", Call.new(Call.new("foo".call, "[]"), "/", 2.int32)
    it_parses "foo[1] /2", Call.new(Call.new("foo".call, "[]", 1.int32), "/", 2.int32)
    it_parses "[1] /2", Call.new(([1.int32] of ASTNode).array, "/", 2.int32)
    it_parses "2**3**4", Call.new(2.int32, "**", Call.new(3.int32, "**", 4.int32))

    it_parses %(foo%i), Call.new("foo".call, "%", "i".call)
    it_parses %(foo%q), Call.new("foo".call, "%", "q".call)
    it_parses %(foo%Q), Call.new("foo".call, "%", "Q".path)
    it_parses %(foo%r), Call.new("foo".call, "%", "r".call)
    it_parses %(foo%x), Call.new("foo".call, "%", "x".call)
    it_parses %(foo%w), Call.new("foo".call, "%", "w".call)
    it_parses %(foo%W), Call.new("foo".call, "%", "W".path)

    it_parses %(foo %i), Call.new("foo".call, "%", "i".call)
    it_parses %(foo %q), Call.new("foo".call, "%", "q".call)
    it_parses %(foo %Q), Call.new("foo".call, "%", "Q".path)
    it_parses %(foo %r), Call.new("foo".call, "%", "r".call)
    it_parses %(foo %x), Call.new("foo".call, "%", "x".call)
    it_parses %(foo %w), Call.new("foo".call, "%", "w".call)
    it_parses %(foo %W), Call.new("foo".call, "%", "W".path)

    it_parses %(foo %i()), "foo".call(([] of ASTNode).array_of(Path.global("Symbol")))
    it_parses %(foo %q()), "foo".call("".string)
    it_parses %(foo %Q()), "foo".call("".string)
    it_parses %(foo %r()), "foo".call(regex(""))
    it_parses %(foo %x()), "foo".call(Call.new("`", "".string))
    it_parses %(foo %w()), "foo".call(([] of ASTNode).array_of(Path.global("String")))

    it_parses %(foo % i()), Call.new("foo".call, "%", "i".call)
    it_parses %(foo % q()), Call.new("foo".call, "%", "q".call)
    it_parses %(foo % Q()), Call.new("foo".call, "%", Generic.new("Q".path, [] of ASTNode))
    it_parses %(foo % r()), Call.new("foo".call, "%", "r".call)
    it_parses %(foo % x()), Call.new("foo".call, "%", "x".call)
    it_parses %(foo % w()), Call.new("foo".call, "%", "w".call)
    it_parses %(foo % W()), Call.new("foo".call, "%", Generic.new("W".path, [] of ASTNode))

    it_parses "!1", Not.new(1.int32)
    it_parses "- 1", Call.new(1.int32, "-")
    it_parses "+ 1", Call.new(1.int32, "+")
    it_parses "~ 1", Call.new(1.int32, "~")
    it_parses "1.~", Call.new(1.int32, "~")
    it_parses "1.!", Not.new(1.int32)
    it_parses "1 && 2", And.new(1.int32, 2.int32)
    it_parses "1 || 2", Or.new(1.int32, 2.int32)
    it_parses "&- 1", Call.new(1.int32, "&-")
    it_parses "&+ 1", Call.new(1.int32, "&+")

    it_parses "1 <=> 2", Call.new(1.int32, "<=>", 2.int32)
    it_parses "1 !~ 2", Call.new(1.int32, "!~", 2.int32)

    it_parses "a = 1", Assign.new("a".var, 1.int32)
    it_parses "a = b = 2", Assign.new("a".var, Assign.new("b".var, 2.int32))
    it_parses "a[] = 1", Call.new("a".call, "[]=", 1.int32)
    it_parses "a.[] = 1", Call.new("a".call, "[]=", 1.int32)

    it_parses "a, b = 1, 2", MultiAssign.new(["a".var, "b".var] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "a, b = 1", MultiAssign.new(["a".var, "b".var] of ASTNode, [1.int32] of ASTNode)
    it_parses "_, _ = 1, 2", MultiAssign.new([Underscore.new, Underscore.new] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "a[0], a[1] = 1, 2", MultiAssign.new([Call.new("a".call, "[]", 0.int32), Call.new("a".call, "[]", 1.int32)] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "a[], a[] = 1, 2", MultiAssign.new([Call.new("a".call, "[]"), Call.new("a".call, "[]")] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "a.foo, a.bar = 1, 2", MultiAssign.new([Call.new("a".call, "foo"), Call.new("a".call, "bar")] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "x = 0; a, b = x += 1", [Assign.new("x".var, 0.int32), MultiAssign.new(["a".var, "b".var] of ASTNode, [OpAssign.new("x".var, "+", 1.int32)] of ASTNode)] of ASTNode
    it_parses "a, b = 1, 2 if 3", If.new(3.int32, MultiAssign.new(["a".var, "b".var] of ASTNode, [1.int32, 2.int32] of ASTNode))

    it_parses "*a = 1", MultiAssign.new(["a".var.splat] of ASTNode, [1.int32] of ASTNode)
    it_parses "*a = 1, 2", MultiAssign.new(["a".var.splat] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "*_ = 1, 2", MultiAssign.new([Underscore.new.splat] of ASTNode, [1.int32, 2.int32] of ASTNode)

    it_parses "*a, b = 1", MultiAssign.new(["a".var.splat, "b".var] of ASTNode, [1.int32] of ASTNode)
    it_parses "a, *b = 1", MultiAssign.new(["a".var, "b".var.splat] of ASTNode, [1.int32] of ASTNode)
    it_parses "a, *b = 1, 2", MultiAssign.new(["a".var, "b".var.splat] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "*a, b = 1, 2, 3, 4", MultiAssign.new(["a".var.splat, "b".var] of ASTNode, [1.int32, 2.int32, 3.int32, 4.int32] of ASTNode)
    it_parses "a, b, *c = 1", MultiAssign.new(["a".var, "b".var, "c".var.splat] of ASTNode, [1.int32] of ASTNode)
    it_parses "a, b, *c = 1, 2", MultiAssign.new(["a".var, "b".var, "c".var.splat] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "_, *_, _, _ = 1, 2, 3", MultiAssign.new([Underscore.new, Underscore.new.splat, Underscore.new, Underscore.new] of ASTNode, [1.int32, 2.int32, 3.int32] of ASTNode)

    it_parses "*a.foo, a.bar = 1", MultiAssign.new([Call.new("a".call, "foo").splat, Call.new("a".call, "bar")] of ASTNode, [1.int32] of ASTNode)
    it_parses "a.foo, *a.bar = 1", MultiAssign.new([Call.new("a".call, "foo"), Call.new("a".call, "bar").splat] of ASTNode, [1.int32] of ASTNode)

    it_parses "@a, b = 1, 2", MultiAssign.new(["@a".instance_var, "b".var] of ASTNode, [1.int32, 2.int32] of ASTNode)
    it_parses "@@a, b = 1, 2", MultiAssign.new(["@@a".class_var, "b".var] of ASTNode, [1.int32, 2.int32] of ASTNode)

    it_parses "あ.い, う.え.お = 1, 2", MultiAssign.new([Call.new("あ".call, "い"), Call.new(Call.new("う".call, "え"), "お")] of ASTNode, [1.int32, 2.int32] of ASTNode)

    assert_syntax_error "b? = 1", %(unexpected token: "=")
    assert_syntax_error "b! = 1", %(unexpected token: "=")

    # #16713
    assert_syntax_error "x &(a) = 1", %(unexpected token: "=")
    assert_syntax_error "y &[b] = 2", %(unexpected token: "=")
    assert_syntax_error "z &{c} = 3", %(unexpected token: "=")
    assert_syntax_error "a, B = 1, 2", "can't assign to constant in multiple assignment"

    assert_syntax_error "1 == 2, a = 4"
    assert_syntax_error "x : String, a = 4"
    assert_syntax_error "b, 1 == 2, a = 4"
    assert_syntax_error "a = 1, 2, 3", "Multiple assignment count mismatch"
    assert_syntax_error "a = 1, b = 2", "Multiple assignment count mismatch"

    assert_syntax_error "*a"
    assert_syntax_error "*a if true"
    assert_syntax_error "*a if true = 2"
    assert_syntax_error "*a, 1 = 2"
    assert_syntax_error "*1, a = 2"
    assert_syntax_error "*a, *b = 1", "splat assignment already specified"

    assert_syntax_error "*a, b, c, d = 1, 2", "Multiple assignment count mismatch"
    assert_syntax_error "a, b, *c, d = 1, 2", "Multiple assignment count mismatch"
    assert_syntax_error "*a, b, c, d, e = 1, 2", "Multiple assignment count mismatch"
    assert_syntax_error "a, b, c, d, *e = 1, 2, 3", "Multiple assignment count mismatch"

    assert_syntax_error "a = *1", %(unexpected token: "*")
    assert_syntax_error "a = *1, 2", %(unexpected token: "*")
    assert_syntax_error "a = 1, *2", %(unexpected token: "*")
    assert_syntax_error "a, b = *1", %(unexpected token: "*")
    assert_syntax_error "a, b = *1, 2", %(unexpected token: "*")
    assert_syntax_error "a, b = 1, *2", %(unexpected token: "*")
    assert_syntax_error "a, *b = *1", %(unexpected token: "*")
    assert_syntax_error "a, *b = *1, 2", %(unexpected token: "*")
    assert_syntax_error "a, *b = 1, *2", %(unexpected token: "*")

    # #11442, #12911
    assert_syntax_error "a, b.<="
    assert_syntax_error "*a == 1"
    assert_syntax_error "*a === 1"

    assert_syntax_error "a {}, b = 1"
    assert_syntax_error "a.b {}, c = 1"

    assert_syntax_error "a.b(), c.d = 1"
    assert_syntax_error "a.b, c.d() = 1"

    assert_syntax_error "a() = 1"
    assert_syntax_error "a {} = 1"
    assert_syntax_error "a.b() = 1"
    assert_syntax_error "a.[]() = 1"
    assert_syntax_error "a() += 1"
    assert_syntax_error "a {} += 1"
    assert_syntax_error "a.b() += 1"
    assert_syntax_error "a.[]() += 1"

    assert_syntax_error "a.[] 0 = 1"
    assert_syntax_error "a.[] 0 += 1"
    assert_syntax_error "a b: 0 = 1"

    it_parses "def foo\n1\nend", Def.new("foo", body: 1.int32)
    it_parses "def downto(n)\n1\nend", Def.new("downto", ["n".arg], 1.int32)
    it_parses "def foo ; 1 ; end", Def.new("foo", body: 1.int32)
    it_parses "def foo; end", Def.new("foo")
    it_parses "def foo(var); end", Def.new("foo", ["var".arg])
    it_parses "def foo(\nvar); end", Def.new("foo", ["var".arg])
    it_parses "def foo(\nvar\n); end", Def.new("foo", ["var".arg])
    it_parses "def foo(var1, var2); end", Def.new("foo", ["var1".arg, "var2".arg])
    it_parses "def foo; 1; 2; end", Def.new("foo", body: [1.int32, 2.int32] of ASTNode)
    it_parses "def foo=(value); end", Def.new("foo=", ["value".arg])
    it_parses "def foo(n); foo(n -1); end", Def.new("foo", ["n".arg], "foo".call(Call.new("n".var, "-", 1.int32)))
    it_parses "def type(type); end", Def.new("type", ["type".arg])

    # #4815
    assert_syntax_error "def foo!=; end", %(unexpected token: "!=")
    assert_syntax_error "def foo?=(x); end", %(unexpected token: "?")

    # iyi: an `end` missing at the end of the file names the innermost
    # construct still open and the line it began on.
    assert_syntax_error "def foo\n  1\n", "expecting 'end' to close the def that began at line 1", 3, 1
    assert_syntax_error "def foo\n  if true\n    1\n  end\n", "expecting 'end' to close the def that began at line 1"
    assert_syntax_error "class Foo\n  def bar\n    while true\n      1\n    end\n  end\n", "expecting 'end' to close the class that began at line 1"
    assert_syntax_error "x = begin\n  1\n", "expecting 'end' to close the begin that began at line 1"
    assert_syntax_error "unless false\n  1\n", "expecting 'end' to close the unless that began at line 1"

    # iyi: a keyword nothing opened, a closer that is missing, a name that
    # is missing, and a definition written with another language's keyword
    # are each a sentence rather than the token the parser wanted.
    assert_syntax_error "def foo\n  1\nend\nend\n", "unexpected 'end': nothing is open for it to close", 4, 1
    assert_syntax_error "x = 1\nputs x\nelse\n", "unexpected 'else': no `if` is open for it"
    assert_syntax_error "case 1\nwhen 1\nend\nwhen 2\n", "unexpected 'when': no `case` is open for it"
    assert_syntax_error "x = [1, 2\nputs x\n", "expecting token ']', not 'puts'; the array literal that began at line 1 is still open", 2, 1
    assert_syntax_error "x = {\"a\" => 1\nputs x\n", "expecting token '}', not 'puts'; the hash literal that began at line 1 is still open"
    assert_syntax_error "foo(1, 2\nputs 1\n", "expecting token ')', not 'puts'; the call that began at line 1 is still open"
    assert_syntax_error "puts (1 + 2\n", "unterminated parenthesized expression", 1, 6
    assert_syntax_error "x = [1, )]", "unexpected token: \")\""
    assert_syntax_error "def 1\nend", "expecting a name after 'def', not '1'"
    assert_syntax_error "macro 1\nend", "expecting a name after 'macro', not '1'"
    assert_syntax_error "x = 1\nputs x.", "expecting a method name after '.', not the end of the file"
    assert_syntax_error "if x == 1 and y\nend", %(unexpected token: "and": `&&` is the spelling here)
    assert_syntax_error "fn f(x : Int32) : Int32\n  x\nend", %(unexpected token: ":": `fn` is a call here, not a keyword - a function is `def name(args) : Type`)
    assert_syntax_error "func f(x : Int32)\n  x\nend", "unexpected 'end': nothing is open for it to close - `func` at line 1 is a call here, not a keyword"
    # iyi: the word somebody brought with them, met where it introduces a
    # constant everywhere else. `const LIMIT = 10` parsed as a call and
    # ended on the semantic's "can't declare constant dynamically", which
    # is about the shape and never about the word; `pub const LIMIT = 10`
    # answered "can't apply `pub` to const", which reads as if `const`
    # were a construct here.
    assert_syntax_error "const LIMIT = 10\nputs LIMIT\n",
      "there is no `const`: a constant is `LIMIT = ...`, uppercase is what makes it one"
    assert_syntax_error "let LIMIT = 10\n", "there is no `let`: a constant is `LIMIT = ...`"
    assert_syntax_error "module kit/all\n\npub const LIMIT = 10\n",
      "there is no `const`: a constant is `LIMIT = ...`"
    # And the loop everywhere else. `in` is a keyword `case` owns, so a
    # `for` line ended on "unexpected 'in': no `case` is open for it",
    # naming a construct nobody had typed.
    assert_syntax_error "for i in 0..3\n  puts i\nend\n",
      "`for` at line 1 is a call here, not a keyword - a range iterates with `(0..3).each do |i| ... end`"
    # And Rust's, which is the spelling this fork is closest to: a bare
    # `fn` has been met since the verbs gate, `pub fn` answered "can't
    # apply `pub` to fn".
    assert_syntax_error "module kit/all\n\npub fn greet() : String\n  \"hi\"\nend\n",
      "there is no `fn`: a function is `pub def name(args) : Type`"

    # #5856
    assert_syntax_error "def foo=(a,b); end", "setter method 'foo=' cannot have more than one parameter"
    assert_syntax_error "def foo=(a = 1, b = 2); end", "setter method 'foo=' cannot have more than one parameter"
    assert_syntax_error "def foo=(*args); end", "setter method 'foo=' cannot have more than one parameter"
    assert_syntax_error "def foo=(**kwargs); end", "setter method 'foo=' cannot have more than one parameter"
    assert_syntax_error "def foo=(&block); end", "setter method 'foo=' cannot have a block"

    # #10397
    describe "multiple parameters and blocks for operators ending in `=`" do
      it_parses "def <=(other, file = 1); end", Def.new("<=", ["other".arg, Arg.new("file", 1.int32)])
      it_parses "def >=(other, file = 1); end", Def.new(">=", ["other".arg, Arg.new("file", 1.int32)])
      it_parses "def ==(other, file = 1); end", Def.new("==", ["other".arg, Arg.new("file", 1.int32)])
      it_parses "def !=(other, file = 1); end", Def.new("!=", ["other".arg, Arg.new("file", 1.int32)])
      it_parses "def []=(other, file = 1); end", Def.new("[]=", ["other".arg, Arg.new("file", 1.int32)])
      it_parses "def ===(other, file = 1); end", Def.new("===", ["other".arg, Arg.new("file", 1.int32)])

      it_parses "def <=(*args, **opts); end", Def.new("<=", ["args".arg], splat_index: 0, double_splat: "opts".arg)
      it_parses "def >=(*args, **opts); end", Def.new(">=", ["args".arg], splat_index: 0, double_splat: "opts".arg)
      it_parses "def ==(*args, **opts); end", Def.new("==", ["args".arg], splat_index: 0, double_splat: "opts".arg)
      it_parses "def !=(*args, **opts); end", Def.new("!=", ["args".arg], splat_index: 0, double_splat: "opts".arg)
      it_parses "def []=(*args, **opts); end", Def.new("[]=", ["args".arg], splat_index: 0, double_splat: "opts".arg)
      it_parses "def ===(*args, **opts); end", Def.new("===", ["args".arg], splat_index: 0, double_splat: "opts".arg)

      it_parses "def <=(*args, **opts, &); end", Def.new("<=", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
      it_parses "def >=(*args, **opts, &); end", Def.new(">=", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
      it_parses "def ==(*args, **opts, &); end", Def.new("==", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
      it_parses "def !=(*args, **opts, &); end", Def.new("!=", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
      it_parses "def []=(*args, **opts, &); end", Def.new("[]=", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
      it_parses "def ===(*args, **opts, &); end", Def.new("===", ["args".arg], splat_index: 0, double_splat: "opts".arg, block_arg: Arg.new(""), block_arity: 0)
    end

    # #5895, #6042, #5997
    %w(
      begin nil true false yield with abstract
      def macro require case select if unless include
      extend class struct module enum while until return
      next break lib fun alias pointerof sizeof
      instance_sizeof offsetof typeof private protected asm out
      end self in
    ).each do |kw|
      assert_syntax_error "def foo(#{kw}); end", "cannot use '#{kw}' as a parameter name", 1, 9
      assert_syntax_error "def foo(foo #{kw}); end", "cannot use '#{kw}' as a parameter name", 1, 13
      it_parses "def foo(#{kw} foo); end", Def.new("foo", [Arg.new("foo", external_name: kw.to_s)])
      it_parses "def foo(@#{kw}); end", Def.new("foo", [Arg.new("__arg0", external_name: kw.to_s)], [Assign.new("@#{kw}".instance_var, "__arg0".var)] of ASTNode)
      it_parses "def foo(@@#{kw}); end", Def.new("foo", [Arg.new("__arg0", external_name: kw.to_s)], [Assign.new("@@#{kw}".class_var, "__arg0".var)] of ASTNode)
      it_parses "def foo(x @#{kw}); end", Def.new("foo", [Arg.new("__arg0", external_name: "x")], [Assign.new("@#{kw}".instance_var, "__arg0".var)] of ASTNode)
      it_parses "def foo(x @@#{kw}); end", Def.new("foo", [Arg.new("__arg0", external_name: "x")], [Assign.new("@@#{kw}".class_var, "__arg0".var)] of ASTNode)

      assert_syntax_error "foo { |#{kw}| }", "cannot use '#{kw}' as a block parameter name", 1, 8
      assert_syntax_error "foo { |(#{kw})| }", "cannot use '#{kw}' as a block parameter name", 1, 9
    end

    # #10917
    %w(
      bar? bar!
    ).each do |name|
      assert_syntax_warning "def foo(#{name}); end", "invalid parameter name: #{name}"
      assert_syntax_warning "def foo(foo #{name}); end", "invalid parameter name: #{name}"
      it_parses "def foo(#{name} foo); end", Def.new("foo", [Arg.new("foo", external_name: name.to_s)])

      assert_syntax_warning "macro foo(#{name}); end", "invalid parameter name: #{name}"
      assert_syntax_warning "macro foo(foo #{name}); end", "invalid parameter name: #{name}"
      it_parses "macro foo(#{name} foo); end", Macro.new("foo", [Arg.new("foo", external_name: name.to_s)], body: MacroLiteral.new(" "))

      it_parses "foo(#{name})", Call.new(nil, "foo", [name.call] of ASTNode)
      it_parses "foo #{name}", Call.new(nil, "foo", [name.call] of ASTNode)

      assert_syntax_warning "foo { |#{name}| }", "invalid parameter name: #{name}"
      assert_syntax_warning "foo { |foo, (#{name})| }", "invalid parameter name: #{name}"

      assert_syntax_warning "foo do |foo, #{name}|\nend", "invalid parameter name: #{name}"
      assert_syntax_warning "foo do |(#{name})|\nend", "invalid parameter name: #{name}"
    end

    it_parses "def self.foo\n1\nend", Def.new("foo", body: 1.int32, receiver: "self".var)
    it_parses "def self.foo()\n1\nend", Def.new("foo", body: 1.int32, receiver: "self".var)
    it_parses "def self.foo=\n1\nend", Def.new("foo=", body: 1.int32, receiver: "self".var)
    it_parses "def self.foo=()\n1\nend", Def.new("foo=", body: 1.int32, receiver: "self".var)
    it_parses "def Foo.foo\n1\nend", Def.new("foo", body: 1.int32, receiver: "Foo".path)
    it_parses "def Foo::Bar.foo\n1\nend", Def.new("foo", body: 1.int32, receiver: ["Foo", "Bar"].path)

    it_parses "def foo; a; end", Def.new("foo", body: "a".call)
    it_parses "def foo(a); a; end", Def.new("foo", ["a".arg], "a".var)
    it_parses "def foo; a = 1; a; end", Def.new("foo", body: [Assign.new("a".var, 1.int32), "a".var] of ASTNode)
    it_parses "def foo; a = 1; a {}; end", Def.new("foo", body: [Assign.new("a".var, 1.int32), Call.new("a", block: Block.new)] of ASTNode)
    it_parses "def foo; a = 1; x { a }; end", Def.new("foo", body: [Assign.new("a".var, 1.int32), Call.new("x", block: Block.new(body: ["a".var] of ASTNode))] of ASTNode)
    it_parses "def foo; x { |a| a }; end", Def.new("foo", body: [Call.new("x", block: Block.new(["a".var], ["a".var] of ASTNode))] of ASTNode)
    it_parses "def foo; x { |_| 1 }; end", Def.new("foo", body: [Call.new("x", block: Block.new(["_".var], [1.int32] of ASTNode))] of ASTNode)
    it_parses "def foo; x { |a, *b| b }; end", Def.new("foo", body: [Call.new("x", block: Block.new(["a".var, "b".var], ["b".var] of ASTNode, splat_index: 1))] of ASTNode)
    assert_syntax_error "x { |*a, *b| }", "splat block parameter already specified"

    it_parses "def foo(var = 1); end", Def.new("foo", [Arg.new("var", 1.int32)])
    it_parses "def foo(var : Int); end", Def.new("foo", [Arg.new("var", restriction: "Int".path)])
    it_parses "def foo(var : self); end", Def.new("foo", [Arg.new("var", restriction: Self.new)])
    it_parses "def foo(var : self?); end", Def.new("foo", [Arg.new("var", restriction: Iyi::Union.new([Self.new, Path.global("Nil")] of ASTNode))])
    it_parses "def foo(var : self.class); end", Def.new("foo", [Arg.new("var", restriction: Metaclass.new(Self.new))])
    it_parses "def foo(var : self*); end", Def.new("foo", [Arg.new("var", restriction: Self.new.pointer_of)])
    it_parses "def foo(var : Int | Double); end", Def.new("foo", [Arg.new("var", restriction: Iyi::Union.new(["Int".path, "Double".path] of ASTNode))])
    it_parses "def foo(var : (Int | Double)); end", Def.new("foo", [Arg.new("var", restriction: Iyi::Union.parens(Iyi::Union.new(["Int".path, "Double".path] of ASTNode)))])
    it_parses "def foo(var : Int?); end", Def.new("foo", [Arg.new("var", restriction: Iyi::Union.new(["Int".path, "Nil".path(true)] of ASTNode))])
    it_parses "def foo(var : Int*); end", Def.new("foo", [Arg.new("var", restriction: "Int".path.pointer_of)])
    it_parses "def foo(var : Int**); end", Def.new("foo", [Arg.new("var", restriction: "Int".path.pointer_of.pointer_of)])
    it_parses "def foo(var : Int -> Double); end", Def.new("foo", [Arg.new("var", restriction: ProcNotation.new(["Int".path] of ASTNode, "Double".path))])
    it_parses "def foo(var : Int, Float -> Double); end", Def.new("foo", [Arg.new("var", restriction: ProcNotation.new(["Int".path, "Float".path] of ASTNode, "Double".path))])
    it_parses "def foo(var : (Int, Float -> Double)); end", Def.new("foo", [Arg.new("var", restriction: Iyi::Union.parens(ProcNotation.new(["Int".path, "Float".path] of ASTNode, "Double".path)))])
    it_parses "def foo(var : (Int, Float) -> Double); end", Def.new("foo", [Arg.new("var", restriction: ProcNotation.new(["Int".path, "Float".path] of ASTNode, "Double".path))])
    it_parses "def foo(var : () -> Double); end", Def.new("foo", [Arg.new("var", restriction: ProcNotation.new([] of ASTNode, "Double".path))])
    it_parses "x : (A -> B)", TypeDeclaration.new("x".var, declared_type: Iyi::Union.parens(ProcNotation.new(["A".path] of ASTNode, "B".path)))
    it_parses "x : (A -> B).class", TypeDeclaration.new("x".var, declared_type: Metaclass.new(Iyi::Union.parens(ProcNotation.new(["A".path] of ASTNode, "B".path))))
    it_parses "alias T = (A*) -> R", Alias.new("T".path, ProcNotation.new([Generic.new(Path.global("Pointer"), ["A".path] of ASTNode, suffix: :asterisk)] of ASTNode, "R".path))
    it_parses "alias T = (A -> ) ->", Alias.new("T".path, ProcNotation.new([ProcNotation.new(["A".path] of ASTNode)] of ASTNode))
    it_parses "def foo(var : Char[256]); end", Def.new("foo", [Arg.new("var", restriction: "Char".static_array_of(256))])
    it_parses "def foo(var : Char[N]); end", Def.new("foo", [Arg.new("var", restriction: "Char".static_array_of("N".path))])
    it_parses "def foo(var : Int32 = 1); end", Def.new("foo", [Arg.new("var", 1.int32, "Int32".path)])
    it_parses "def foo(var : Int32 -> = 1); end", Def.new("foo", [Arg.new("var", 1.int32, ProcNotation.new(["Int32".path] of ASTNode))])
    it_parses "def foo; yield; end", Def.new("foo", body: Yield.new, block_arity: 0)
    it_parses "def foo; yield 1; end", Def.new("foo", body: Yield.new([1.int32] of ASTNode), block_arity: 1)
    it_parses "def foo; yield 1; yield; end", Def.new("foo", body: [Yield.new([1.int32] of ASTNode), Yield.new] of ASTNode, block_arity: 1)
    it_parses "def foo; yield(1); end", Def.new("foo", body: [Yield.new([1.int32] of ASTNode, has_parentheses: true)] of ASTNode, block_arity: 1)
    it_parses "def foo(a, b = a); end", Def.new("foo", [Arg.new("a"), Arg.new("b", "a".var)])
    it_parses "def foo(&block); end", Def.new("foo", block_arg: Arg.new("block"), block_arity: 0)
    it_parses "def foo(&); end", Def.new("foo", block_arg: Arg.new(""), block_arity: 0)
    it_parses "def foo(&\n); end", Def.new("foo", block_arg: Arg.new(""), block_arity: 0)
    it_parses "def foo(a, &block); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block"), block_arity: 0)
    it_parses "def foo(a, &block : Int -> Double); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path] of ASTNode, "Double".path)), block_arity: 1)
    it_parses "def foo(a, &block : ((Int -> Double))); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: Union.parens(Union.parens(ProcNotation.new(["Int".path] of ASTNode, "Double".path)))), block_arity: 1)
    it_parses "def foo(a, & : Int -> Double); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("", restriction: ProcNotation.new(["Int".path] of ASTNode, "Double".path)), block_arity: 1)
    it_parses "def foo(a, &block : Int, Float -> Double); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path, "Float".path] of ASTNode, "Double".path)), block_arity: 2)
    it_parses "def foo(a, &block : Int, self -> Double); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path, Self.new] of ASTNode, "Double".path)), block_arity: 2)
    it_parses "def foo(a, &block : -> Double); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(nil, "Double".path)), block_arity: 0)
    it_parses "def foo(a, &block : Int -> ); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path] of ASTNode)), block_arity: 1)
    it_parses "def foo(a, &block : self -> self); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new([Self.new] of ASTNode, Self.new)), block_arity: 1)
    it_parses "def foo(a, &block : Foo); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: Path.new("Foo")), block_arity: 0)
    it_parses "def foo; with a yield; end", Def.new("foo", body: Yield.new(scope: "a".call), block_arity: 1)
    it_parses "def foo; with a yield 1; end", Def.new("foo", body: Yield.new([1.int32] of ASTNode, "a".call), block_arity: 1)
    it_parses "def foo; a = 1; with a yield a; end", Def.new("foo", body: [Assign.new("a".var, 1.int32), Yield.new(["a".var] of ASTNode, "a".var)] of ASTNode, block_arity: 1)
    it_parses "def foo(@var); end", Def.new("foo", [Arg.new("var")], [Assign.new("@var".instance_var, "var".var)] of ASTNode)
    it_parses "def foo(@var); 1; end", Def.new("foo", [Arg.new("var")], [Assign.new("@var".instance_var, "var".var), 1.int32] of ASTNode)
    it_parses "def foo(@var = 1); 1; end", Def.new("foo", [Arg.new("var", 1.int32)], [Assign.new("@var".instance_var, "var".var), 1.int32] of ASTNode)
    it_parses "def foo(@@var); end", Def.new("foo", [Arg.new("var")], [Assign.new("@@var".class_var, "var".var)] of ASTNode)
    it_parses "def foo(@@var); 1; end", Def.new("foo", [Arg.new("var")], [Assign.new("@@var".class_var, "var".var), 1.int32] of ASTNode)
    it_parses "def foo(@@var = 1); 1; end", Def.new("foo", [Arg.new("var", 1.int32)], [Assign.new("@@var".class_var, "var".var), 1.int32] of ASTNode)
    it_parses "def foo(&@block); end", Def.new("foo", body: Assign.new("@block".instance_var, "block".var), block_arg: Arg.new("block"), block_arity: 0)

    # Defs with annotated parameters
    it_parses "def foo(@[Foo] var); end", Def.new("foo", ["var".arg(annotations: ["Foo".ann])])
    it_parses "def foo(@[Foo] outer inner); end", Def.new("foo", ["inner".arg(annotations: ["Foo".ann], external_name: "outer")])
    it_parses "def foo(@[Foo]  var); end", Def.new("foo", ["var".arg(annotations: ["Foo".ann])])
    it_parses "def foo(a, @[Foo] var); end", Def.new("foo", ["a".arg, "var".arg(annotations: ["Foo".ann])])
    it_parses "def foo(a, @[Foo] &block); end", Def.new("foo", ["a".arg], block_arg: "block".arg(annotations: ["Foo".ann]), block_arity: 0)
    it_parses "def foo(@[Foo] @var); end", Def.new("foo", ["var".arg(annotations: ["Foo".ann])], [Assign.new("@var".instance_var, "var".var)] of ASTNode)
    it_parses "def foo(@[Foo] var : Int32); end", Def.new("foo", ["var".arg(restriction: "Int32".path, annotations: ["Foo".ann])])
    it_parses "def foo(@[Foo] @[Bar] var : Int32); end", Def.new("foo", ["var".arg(restriction: "Int32".path, annotations: ["Foo".ann, "Bar".ann])])
    it_parses "def foo(@[Foo] &@block); end", Def.new("foo", body: Assign.new("@block".instance_var, "block".var), block_arg: "block".arg(annotations: ["Foo".ann]), block_arity: 0)
    it_parses "def foo(@[Foo] *args); end", Def.new("foo", args: ["args".arg(annotations: ["Foo".ann])], splat_index: 0)
    it_parses "def foo(@[Foo] **args); end", Def.new("foo", double_splat: "args".arg(annotations: ["Foo".ann]))
    it_parses <<-CODE, Def.new("foo", ["id".arg(restriction: "Int32".path, annotations: ["Foo".ann]), "name".arg(restriction: "String".path, annotations: ["Bar".ann])])
      def foo(
        @[Foo]
        id : Int32,
        @[Bar] name : String
      ); end
    CODE

    it_parses "def foo(\n&block\n); end", Def.new("foo", block_arg: Arg.new("block"), block_arity: 0)
    it_parses "def foo(&block :\n Int ->); end", Def.new("foo", block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path] of ASTNode)), block_arity: 1)
    it_parses "def foo(&block : Int ->\n); end", Def.new("foo", block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path] of ASTNode)), block_arity: 1)

    it_parses "def foo(a, &block : *Int -> ); end", Def.new("foo", [Arg.new("a")], block_arg: Arg.new("block", restriction: ProcNotation.new(["Int".path.splat] of ASTNode)), block_arity: 1)

    it_parses "def foo(x, *args, y = 2); 1; end", Def.new("foo", args: ["x".arg, "args".arg, Arg.new("y", default_value: 2.int32)], body: 1.int32, splat_index: 1)
    it_parses "def foo(x, *args, y = 2, w, z = 3); 1; end", Def.new("foo", args: ["x".arg, "args".arg, Arg.new("y", default_value: 2.int32), "w".arg, Arg.new("z", default_value: 3.int32)], body: 1.int32, splat_index: 1)
    it_parses "def foo(x, *, y); 1; end", Def.new("foo", args: ["x".arg, "".arg, "y".arg], body: 1.int32, splat_index: 1)
    assert_syntax_error "def foo(x, *); 1; end", "named parameters must follow bare *"
    it_parses "def foo(x, *, y, &); 1; end", Def.new("foo", args: ["x".arg, "".arg, "y".arg], body: 1.int32, splat_index: 1, block_arg: Arg.new(""), block_arity: 0)

    assert_syntax_error "def foo(var = 1 : Int32); end", "the syntax for a parameter with a default value V and type T is `param : T = V`"
    assert_syntax_error "def foo(var = x : Int); end", "the syntax for a parameter with a default value V and type T is `param : T = V`"

    it_parses "def foo(**args)\n1\nend", Def.new("foo", body: 1.int32, double_splat: "args".arg)
    it_parses "def foo(x, **args)\n1\nend", Def.new("foo", body: 1.int32, args: ["x".arg], double_splat: "args".arg)
    it_parses "def foo(x, **args, &block)\n1\nend", Def.new("foo", body: 1.int32, args: ["x".arg], double_splat: "args".arg, block_arg: "block".arg, block_arity: 0)
    it_parses "def foo(**args)\nargs\nend", Def.new("foo", body: "args".var, double_splat: "args".arg)
    it_parses "def foo(x = 1, **args)\n1\nend", Def.new("foo", body: 1.int32, args: [Arg.new("x", default_value: 1.int32)], double_splat: "args".arg)
    it_parses "def foo(**args : Foo)\n1\nend", Def.new("foo", body: 1.int32, double_splat: Arg.new("args", restriction: "Foo".path))
    it_parses "def foo(**args : **Foo)\n1\nend", Def.new("foo", body: 1.int32, double_splat: Arg.new("args", restriction: DoubleSplat.new("Foo".path)))

    assert_syntax_error "def foo(**args, **args2); end", "only block parameter is allowed after double splat"
    assert_syntax_error "def foo(**args, x); end", "only block parameter is allowed after double splat"
    assert_syntax_error "def foo(**args, *x); end", "only block parameter is allowed after double splat"

    it_parses "def foo(x y); y; end", Def.new("foo", args: [Arg.new("y", external_name: "x")], body: "y".var)
    it_parses "def foo(x @var); end", Def.new("foo", [Arg.new("var", external_name: "x")], [Assign.new("@var".instance_var, "var".var)] of ASTNode)
    it_parses "def foo(x @@var); end", Def.new("foo", [Arg.new("var", external_name: "x")], [Assign.new("@@var".class_var, "var".var)] of ASTNode)
    assert_syntax_error "def foo(_ y); y; end"
    assert_syntax_error "def foo(\"\" y); y; end", "external parameter name cannot be empty"

    it_parses %(def foo("bar qux" y); y; end), Def.new("foo", args: [Arg.new("y", external_name: "bar qux")], body: "y".var)

    assert_syntax_error "def foo(x x); 1; end", "when specified, external name must be different than internal name"
    assert_syntax_error "def foo(x @x); 1; end", "when specified, external name must be different than internal name"
    assert_syntax_error "def foo(x @@x); 1; end", "when specified, external name must be different than internal name"

    assert_syntax_error "def foo(*a foo); end"
    assert_syntax_error "def foo(**a foo); end"
    assert_syntax_error "def foo(&a foo); end"

    it_parses "macro foo(**args)\n1\nend", Macro.new("foo", body: MacroLiteral.new("1\n"), double_splat: "args".arg)

    assert_syntax_error "macro foo(\"\" y); end", "external parameter name cannot be empty"

    assert_syntax_error "macro foo(x, *); 1; end", "named parameters must follow bare *"
    assert_syntax_error "macro foo(**x, **y)", "only block parameter is allowed after double splat"
    assert_syntax_error "macro foo(**x, y)", "only block parameter is allowed after double splat"

    it_parses "abstract def foo", Def.new("foo", abstract: true)
    it_parses "abstract def foo; 1", [Def.new("foo", abstract: true), 1.int32]
    it_parses "abstract def foo\n1", [Def.new("foo", abstract: true), 1.int32]
    it_parses "abstract def foo(x)", Def.new("foo", ["x".arg], abstract: true)

    assert_syntax_error "def foo var; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo var\n end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo &block ; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo &block : Int -> Double ; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo @var, &block; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo @@var, &block; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "def foo *y; 1; end", "parentheses are mandatory for def parameters"

    it_parses "def foo(x : U) forall U; end", Def.new("foo", args: [Arg.new("x", restriction: "U".path)], free_vars: %w(U))
    it_parses "def foo(x : U) forall T, U; end", Def.new("foo", args: [Arg.new("x", restriction: "U".path)], free_vars: %w(T U))
    it_parses "def foo(x : U) : Int32 forall T, U; end", Def.new("foo", args: [Arg.new("x", restriction: "U".path)], return_type: "Int32".path, free_vars: %w(T U))
    assert_syntax_error "def foo(x : U) forall; end"
    assert_syntax_error "def foo(x : U) forall U,; end"
    assert_syntax_error "def foo(x : U) forall U, U; end", "duplicated free variable name: U"

    it_parses "foo", "foo".call
    it_parses "foo()", "foo".call
    it_parses "foo(1)", "foo".call(1.int32)
    it_parses "foo 1", "foo".call(1.int32)
    it_parses "foo 1\n", "foo".call(1.int32)
    it_parses "foo 1;", "foo".call(1.int32)
    it_parses "foo 1, 2", "foo".call(1.int32, 2.int32)
    it_parses "foo (1 + 2), 3", "foo".call(Expressions.new([Call.new(1.int32, "+", 2.int32)] of ASTNode), 3.int32)
    it_parses "foo(1 + 2)", "foo".call(Call.new(1.int32, "+", 2.int32))
    it_parses "foo -1.0, -2.0", "foo".call(-1.float64, -2.float64)
    it_parses "foo(\n1)", "foo".call(1.int32)
    it_parses "::foo", Call.new("foo", [] of ASTNode, nil, nil, nil, true)

    it_parses "foo + 1", Call.new("foo".call, "+", 1.int32)
    it_parses "foo +1", Call.new("foo", 1.int32)
    it_parses "foo +1.0", Call.new("foo", 1.float64)
    it_parses "foo +1_i64", Call.new("foo", 1.int64)
    it_parses "foo = 1; foo +1", [Assign.new("foo".var, 1.int32), Call.new("foo".var, "+", 1.int32)]
    it_parses "foo = 1; foo(+1)", [Assign.new("foo".var, 1.int32), Call.new("foo", 1.int32)]
    it_parses "foo = 1; foo -1", [Assign.new("foo".var, 1.int32), Call.new("foo".var, "-", 1.int32)]
    it_parses "foo = 1; foo(-1)", [Assign.new("foo".var, 1.int32), Call.new("foo", -1.int32)]
    it_parses "foo = 1; b = 2; foo -b", [Assign.new("foo".var, 1.int32), Assign.new("b".var, 2.int32), Call.new("foo".var, "-", "b".var)]
    it_parses "foo = 1; b = 2; foo +b", [Assign.new("foo".var, 1.int32), Assign.new("b".var, 2.int32), Call.new("foo".var, "+", "b".var)]
    it_parses "foo = 1; foo a: 1", Expressions.new([Assign.new("foo".var, 1.int32), Call.new("foo", named_args: [NamedArgument.new("a", 1.int32)])] of ASTNode)
    it_parses "foo = 1; foo {}", Expressions.new([Assign.new("foo".var, 1.int32), Call.new("foo", block: Block.new)] of ASTNode)
    it_parses "foo = 1; foo &x", Expressions.new([Assign.new("foo".var, 1.int32), Call.new("foo", block_arg: "x".call)] of ASTNode)
    it_parses "def foo(x)\n x\nend; foo = 1; b = 2; foo -b", [Def.new("foo", ["x".arg], "x".var), Assign.new("foo".var, 1.int32), Assign.new("b".var, 2.int32), Call.new("foo".var, "-", "b".var)]
    it_parses "def foo(x)\n x\nend; foo = 1; b = 2; foo +b", [Def.new("foo", ["x".arg], "x".var), Assign.new("foo".var, 1.int32), Assign.new("b".var, 2.int32), Call.new("foo".var, "+", "b".var)]

    it_parses "foo(&block)", Call.new("foo", block_arg: "block".call)
    it_parses "foo &block", Call.new("foo", block_arg: "block".call)
    it_parses "a.foo &block", Call.new("a".call, "foo", block_arg: "block".call)
    it_parses "a.foo(&block)", Call.new("a".call, "foo", block_arg: "block".call)

    it_parses "foo(&.block)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block")))
    it_parses "foo &.block", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block")))
    it_parses "foo &./(1)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "/", 1.int32)))
    it_parses "foo &.%(1)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "%", 1.int32)))
    it_parses "foo &.block(1)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block", 1.int32)))
    it_parses "foo &.+(2)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "+", 2.int32)))
    it_parses "foo &.bar.baz", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "bar"), "baz")))
    it_parses "foo(&.bar.baz)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "bar"), "baz")))
    it_parses "foo &.block[]", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "block"), "[]")))
    it_parses "foo &.block[0]", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "block"), "[]", 0.int32)))
    it_parses "foo &.block=(0)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block=", 0.int32)))
    it_parses "foo &.block = (0)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block=", Expressions.new([0.int32] of ASTNode).tap(&.keyword = :paren)))) # 16875
    it_parses "foo &.block = 0", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block=", 0.int32)))
    it_parses "foo &.block[] = 1", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "block"), "[]=", 1.int32)))
    it_parses "foo &.block[0] = 1", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Call.new(Var.new("__arg0"), "block"), "[]=", 0.int32, 1.int32)))
    it_parses "foo &.[]", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "[]")))
    it_parses "foo &.[0]", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "[]", 0.int32)))
    it_parses "foo &.[] = 1", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "[]=", 1.int32)))
    it_parses "foo &.[0] = 1", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "[]=", 0.int32, 1.int32)))
    it_parses "foo(&.is_a?(T))", Call.new("foo", block: Block.new([Var.new("__arg0")], IsA.new(Var.new("__arg0"), "T".path)))
    it_parses "foo(&.!)", Call.new("foo", block: Block.new([Var.new("__arg0")], Not.new(Var.new("__arg0"))))
    it_parses "foo(&.responds_to?(:foo))", Call.new("foo", block: Block.new([Var.new("__arg0")], RespondsTo.new(Var.new("__arg0"), "foo")))
    it_parses "foo &.each {\n}", Call.new("foo", block: Block.new(["__arg0".var], Call.new("__arg0".var, "each", block: Block.new)))
    it_parses "foo &.each do\nend", Call.new("foo", block: Block.new(["__arg0".var], Call.new("__arg0".var, "each", block: Block.new)))
    it_parses "foo &.@bar", Call.new("foo", block: Block.new(["__arg0".var], ReadInstanceVar.new("__arg0".var, "@bar")))
    it_parses "foo &.@bar.baz", Call.new("foo", block: Block.new(["__arg0".var], Call.new(ReadInstanceVar.new("__arg0".var, "@bar"), "baz")))
    it_parses "foo(&.@bar.baz)", Call.new("foo", block: Block.new(["__arg0".var], Call.new(ReadInstanceVar.new("__arg0".var, "@bar"), "baz")))
    it_parses "foo &.@bar[baz]", Call.new("foo", block: Block.new(["__arg0".var], Call.new(ReadInstanceVar.new("__arg0".var, "@bar"), "[]", Call.new("baz"))))
    it_parses "foo &.@bar.@baz", Call.new("foo", block: Block.new(["__arg0".var], ReadInstanceVar.new(ReadInstanceVar.new("__arg0".var, "@bar"), "@baz")))

    it_parses "foo(&.as(T))", Call.new("foo", block: Block.new([Var.new("__arg0")], Cast.new(Var.new("__arg0"), "T".path)))
    it_parses "foo(&.as(T).bar)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Cast.new(Var.new("__arg0"), "T".path), "bar")))
    it_parses "foo &.as(T)", Call.new("foo", block: Block.new([Var.new("__arg0")], Cast.new(Var.new("__arg0"), "T".path)))
    it_parses "foo &.as(T).bar", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Cast.new(Var.new("__arg0"), "T".path), "bar")))

    it_parses "foo(&.as?(T))", Call.new("foo", block: Block.new([Var.new("__arg0")], NilableCast.new(Var.new("__arg0"), "T".path)))
    it_parses "foo(&.as?(T).bar)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(NilableCast.new(Var.new("__arg0"), "T".path), "bar")))
    it_parses "foo &.as?(T)", Call.new("foo", block: Block.new([Var.new("__arg0")], NilableCast.new(Var.new("__arg0"), "T".path)))
    it_parses "foo &.as?(T).bar", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(NilableCast.new(Var.new("__arg0"), "T".path), "bar")))
    it_parses "foo(\n  &.block\n)", Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "block")))

    it_parses "foo(&.bar)/2", Call.new(Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "bar"))), "/", 2.int32)
    it_parses "foo do end/2", Call.new(Call.new("foo", block: Block.new(body: Nop.new)), "/", 2.int32)
    it_parses "foo { }/2", Call.new(Call.new("foo", block: Block.new(body: Nop.new)), "/", 2.int32)
    it_parses "foo(&.bar)/ 2", Call.new(Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "bar"))), "/", 2.int32)
    it_parses "foo do end/ 2", Call.new(Call.new("foo", block: Block.new(body: Nop.new)), "/", 2.int32)
    it_parses "foo { }/ 2", Call.new(Call.new("foo", block: Block.new(body: Nop.new)), "/", 2.int32)

    it_parses "foo.[0]", Call.new("foo".call, "[]", 0.int32)
    it_parses "foo.[0] = 1", Call.new("foo".call, "[]=", [0.int32, 1.int32] of ASTNode)

    it_parses "foo(a: 1, b: 2)", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "foo(1, a: 1, b: 2)", Call.new("foo", [1.int32] of ASTNode, named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "foo a: 1, b: 2", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "foo 1, a: 1, b: 2", Call.new("foo", [1.int32] of ASTNode, named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "foo 1, a: 1, b: 2\n1", [Call.new("foo", [1.int32] of ASTNode, named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)]), 1.int32]
    it_parses "foo(a: 1\n)", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32)])
    it_parses "foo(\na: 1,\n)", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32)])

    assert_syntax_error "foo(\"\": 1)", "named argument cannot have an empty name"

    it_parses %(foo("foo bar": 1, "baz": 2)), Call.new("foo", named_args: [NamedArgument.new("foo bar", 1.int32), NamedArgument.new("baz", 2.int32)])
    it_parses %(foo "foo bar": 1, "baz": 2), Call.new("foo", named_args: [NamedArgument.new("foo bar", 1.int32), NamedArgument.new("baz", 2.int32)])

    it_parses %(foo(Foo: 1, Bar: 2)), Call.new("foo", named_args: [NamedArgument.new("Foo", 1.int32), NamedArgument.new("Bar", 2.int32)])

    it_parses "x.foo(a: 1, b: 2)", Call.new("x".call, "foo", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "x.foo a: 1, b: 2 ", Call.new("x".call, "foo", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])

    it_parses "x[a: 1, b: 2]", Call.new("x".call, "[]", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "x[a: 1, b: 2,]", Call.new("x".call, "[]", named_args: [NamedArgument.new("a", 1.int32), NamedArgument.new("b", 2.int32)])
    it_parses "x[{1}]", Call.new("x".call, "[]", TupleLiteral.new([1.int32] of ASTNode))
    it_parses "x[+ 1]", Call.new("x".call, "[]", Call.new(1.int32, "+"))

    it_parses "foo(a: 1, &block)", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32)], block_arg: "block".call)
    it_parses "foo a: 1, &block", Call.new("foo", named_args: [NamedArgument.new("a", 1.int32)], block_arg: "block".call)
    it_parses "foo a: b(1) do\nend", Call.new("foo", named_args: [NamedArgument.new("a", Call.new("b", 1.int32))], block: Block.new)

    it_parses "Foo.bar x.y do\nend", Call.new("Foo".path, "bar", args: [Call.new("x".call, "y")] of ASTNode, block: Block.new)

    it_parses "x = 1; foo x do\nend", [Assign.new("x".var, 1.int32), Call.new("foo", ["x".var] of ASTNode, Block.new)]
    it_parses "x = 1; foo x { }", [Assign.new("x".var, 1.int32), Call.new("foo", [Call.new("x", block: Block.new)] of ASTNode)]
    it_parses "x = 1; foo x {\n}", [Assign.new("x".var, 1.int32), Call.new("foo", [Call.new("x", block: Block.new)] of ASTNode)]
    it_parses "foo x do\nend", Call.new("foo", ["x".call] of ASTNode, Block.new)
    it_parses "foo x, y do\nend", Call.new("foo", ["x".call, "y".call] of ASTNode, Block.new)
    it_parses "foo(bar do\nend)", Call.new("foo", [Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "foo(bar { })", Call.new("foo", [Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "(bar do\nend)", Expressions.new([Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "(bar do\nend)", Expressions.new([Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "(foo bar do\nend)", Expressions.new([Call.new("foo", ["bar".call] of ASTNode, Block.new)] of ASTNode)
    it_parses "(baz; bar do\nend)", Expressions.new(["baz".call, Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "(bar {})", Expressions.new([Call.new("bar", [] of ASTNode, Block.new)] of ASTNode)
    it_parses "(a;\nb)", Expressions.new([Call.new("a"), Call.new("b")] of ASTNode)
    it_parses "1.x; foo do\nend", [Call.new(1.int32, "x"), Call.new("foo", block: Block.new)] of ASTNode
    it_parses "x = 1; foo.bar x do\nend", [Assign.new("x".var, 1.int32), Call.new("foo".call, "bar", ["x".var] of ASTNode, Block.new)]

    describe "block associativity" do
      describe "surprise one: binds to second-to-the-right (#15303)" do
        it_parses "a b c d e do; end", Call.new("a", Call.new("b", Call.new("c", Call.new("d", Call.new("e"), block: Block.new))))
        it_parses "a b c d e {}", Call.new("a", Call.new("b", Call.new("c", Call.new("d", Call.new("e", block: Block.new)))))
      end

      describe "surprise two: block chains bind right-to-left starting from second-to-the-right (#15303)" do
        it_parses "a b c d e do 1 end do 2 end { 3 } do 4 end", Call.new("a",
          Call.new("b",
            Call.new("c",
              Call.new("d",
                Call.new("e"),
                block: Block.new(body: 1.int32)
              ),
              block: Block.new(body: 2.int32)
            ),
            block: Block.new(body: 3.int32)
          ),
          block: Block.new(body: 4.int32))
        it_parses "a b c d e { 1 } { 2 } do 3 end { 4 }", Call.new("a",
          Call.new("b",
            Call.new("c",
              Call.new("d",
                Call.new("e",
                  block: Block.new(body: 1.int32)
                ),
                block: Block.new(body: 2.int32)
              ),
              block: Block.new(body: 3.int32)
            ),
            block: Block.new(body: 4.int32))
        )
      end

      describe "surprise three: arguments affect block binding (#15303)" do
        it_parses "a b c d e 1, 2 do; end", Call.new("a", Call.new("b", Call.new("c", Call.new("d", Call.new("e", 1.int32, 2.int32, block: Block.new)))))
        it_parses "a b c d e 1, 2 {}", Call.new("a", Call.new("b", Call.new("c", Call.new("d", Call.new("e", 1.int32, 2.int32, block: Block.new)))))
      end

      describe "surprise four: parentheses affect block binding (#15303)" do
        it_parses "a 1, (2), b do end", Call.new("a", 1.int32, Expressions.new([2.int32] of ASTNode), Call.new("b", block: Block.new))
        it_parses "a 1, (2), b {}", Call.new("a", 1.int32, Expressions.new([2.int32] of ASTNode), Call.new("b", block: Block.new))
      end
    end

    it_parses "foo do\n//\nend", Call.new("foo", [] of ASTNode, Block.new(body: regex("")))
    it_parses "foo x do\n//\nend", Call.new("foo", ["x".call] of ASTNode, Block.new(body: regex("")))
    it_parses "foo(x) do\n//\nend", Call.new("foo", ["x".call] of ASTNode, Block.new(body: regex("")))

    it_parses "foo !false", Call.new("foo", [Not.new(false.bool)] of ASTNode)
    it_parses "!a && b", And.new(Not.new("a".call), "b".call)

    it_parses "foo.bar.baz", Call.new(Call.new("foo".call, "bar"), "baz")
    it_parses "f.x Foo.new", Call.new("f".call, "x", [Call.new("Foo".path, "new")] of ASTNode)
    it_parses "f.x = Foo.new", Call.new("f".call, "x=", [Call.new("Foo".path, "new")] of ASTNode)
    it_parses "f.x = - 1", Call.new("f".call, "x=", [Call.new(1.int32, "-")] of ASTNode)

    describe "abbreviated assignment" do
      it_parses "f.x += 2", OpAssign.new(Call.new("f".call, "x"), "+", 2.int32)
      it_parses "f.x -= 2", OpAssign.new(Call.new("f".call, "x"), "-", 2.int32)
      it_parses "f.x *= 2", OpAssign.new(Call.new("f".call, "x"), "*", 2.int32)
      it_parses "f.x /= 2", OpAssign.new(Call.new("f".call, "x"), "/", 2.int32)
      it_parses "f.x //= 2", OpAssign.new(Call.new("f".call, "x"), "//", 2.int32)
      it_parses "f.x %= 2", OpAssign.new(Call.new("f".call, "x"), "%", 2.int32)
      it_parses "f.x |= 2", OpAssign.new(Call.new("f".call, "x"), "|", 2.int32)
      it_parses "f.x &= 2", OpAssign.new(Call.new("f".call, "x"), "&", 2.int32)
      it_parses "f.x ^= 2", OpAssign.new(Call.new("f".call, "x"), "^", 2.int32)
      it_parses "f.x **= 2", OpAssign.new(Call.new("f".call, "x"), "**", 2.int32)
      it_parses "f.x <<= 2", OpAssign.new(Call.new("f".call, "x"), "<<", 2.int32)
      it_parses "f.x >>= 2", OpAssign.new(Call.new("f".call, "x"), ">>", 2.int32)
      it_parses "f.x &+= 2", OpAssign.new(Call.new("f".call, "x"), "&+", 2.int32)
      it_parses "f.x &-= 2", OpAssign.new(Call.new("f".call, "x"), "&-", 2.int32)
      it_parses "f.x &*= 2", OpAssign.new(Call.new("f".call, "x"), "&*", 2.int32)
    end

    ["/", "<", "<=", "==", "!=", "=~", "!~", ">", ">=", "+", "-", "*", "/", "~", "%", "&", "|", "^", "**", "==="].each do |op|
      it_parses "def #{op}; end;", Def.new(op)
      it_parses "def #{op}(); end;", Def.new(op)
      it_parses "def self.#{op}; end;", Def.new(op, receiver: "self".var)
      it_parses "def self.#{op}(); end;", Def.new(op, receiver: "self".var)
    end

    ["<<", "<", "<=", "==", ">>", ">", ">=", "+", "-", "*", "/", "//", "%", "|", "&", "^", "**", "===", "=~", "!~", "&+", "&-", "&*", "&**"].each do |op|
      it_parses "1 #{op} 2", Call.new(1.int32, op, 2.int32)
      it_parses "n #{op} 2", Call.new("n".call, op, 2.int32)
      it_parses "foo(n #{op} 2)", Call.new("foo", Call.new("n".call, op, 2.int32))
      it_parses "foo(0, n #{op} 2)", Call.new("foo", 0.int32, Call.new("n".call, op, 2.int32))
      it_parses "foo(a: n #{op} 2)", Call.new("foo", [] of ASTNode, named_args: [NamedArgument.new("a", Call.new("n".call, op, 2.int32))])
      it_parses "foo(z: 0, a: n #{op} 2)", Call.new("foo", [] of ASTNode, named_args: [NamedArgument.new("z", 0.int32), NamedArgument.new("a", Call.new("n".call, op, 2.int32))])
      it_parses "def #{op}(); end", Def.new(op)

      it_parses "foo = 1; ->foo.#{op}(Int32)", [Assign.new("foo".var, 1.int32), ProcPointer.new("foo".var, op, ["Int32".path] of ASTNode)]
      it_parses "->Foo.#{op}(Int32)", ProcPointer.new("Foo".path, op, ["Int32".path] of ASTNode)
    end

    ["[]", "[]="].each do |op|
      it_parses "foo = 1; ->foo.#{op}(Int32)", [Assign.new("foo".var, 1.int32), ProcPointer.new("foo".var, op, ["Int32".path] of ASTNode)]
      it_parses "->Foo.#{op}(Int32)", ProcPointer.new("Foo".path, op, ["Int32".path] of ASTNode)
    end

    ["bar", "+", "-", "*", "/", "<", "<=", "==", ">", ">=", "%", "|", "&", "^", "**", "===", "=~", "!=", "[]=", "!~"].each do |name|
      it_parses "foo.#{name}", Call.new("foo".call, name)
      it_parses "foo.#{name} 1, 2", Call.new("foo".call, name, 1.int32, 2.int32)
      it_parses "foo.#{name}(1, 2)", Call.new("foo".call, name, 1.int32, 2.int32)
      it_parses "foo.#{name}(1, 2) { 3 }", Call.new("foo".call, name, args: [1.int32, 2.int32] of ASTNode, block: Block.new(body: 3.int32))
      it_parses "foo.#{name} do end", Call.new("foo".call, name, block: Block.new)
    end

    ["+", "-", "*", "/", "//", "%", "|", "&", "^", "**", "<<", ">>", "&+", "&-", "&*"].each do |op|
      it_parses "a = 1; a #{op}= 1", [Assign.new("a".var, 1.int32), OpAssign.new("a".var, op, 1.int32)]
      it_parses "a = 1; a #{op}=\n1", [Assign.new("a".var, 1.int32), OpAssign.new("a".var, op, 1.int32)]
      it_parses "a.b #{op}=\n1", OpAssign.new(Call.new("a".call, "b"), op, 1.int32)
    end

    it_parses "a = 1; a &&= 1", [Assign.new("a".var, 1.int32), OpAssign.new("a".var, "&&", 1.int32)]
    it_parses "a = 1; a ||= 1", [Assign.new("a".var, 1.int32), OpAssign.new("a".var, "||", 1.int32)]

    it_parses "a = 1; a[2] &&= 3", [Assign.new("a".var, 1.int32), OpAssign.new(Call.new("a".var, "[]", 2.int32), "&&", 3.int32)]
    it_parses "a = 1; a[2] ||= 3", [Assign.new("a".var, 1.int32), OpAssign.new(Call.new("a".var, "[]", 2.int32), "||", 3.int32)]

    it_parses "if foo; 1; end", If.new("foo".call, 1.int32)
    it_parses "if foo\n1\nend", If.new("foo".call, 1.int32)
    it_parses "if foo; 1; else; 2; end", If.new("foo".call, 1.int32, 2.int32)
    it_parses "if foo\n1\nelse\n2\nend", If.new("foo".call, 1.int32, 2.int32)
    it_parses "if foo; 1; elsif bar; 2; else 3; end", If.new("foo".call, 1.int32, If.new("bar".call, 2.int32, 3.int32))

    it_parses "include Foo", Include.new("Foo".path)
    it_parses "include Foo\nif true; end", [Include.new("Foo".path), If.new(true.bool)]
    it_parses "extend Foo", Extend.new("Foo".path)
    it_parses "extend Foo\nif true; end", [Extend.new("Foo".path), If.new(true.bool)]
    it_parses "extend self", Extend.new(Self.new)

    it_parses "unless foo; 1; end", Unless.new("foo".call, 1.int32)
    it_parses "unless foo; 1; else; 2; end", Unless.new("foo".call, 1.int32, 2.int32)

    it_parses "class Foo; end", ClassDef.new("Foo".path)
    it_parses "class Foo\nend", ClassDef.new("Foo".path)
    it_parses "class Foo\ndef foo; end; end", ClassDef.new("Foo".path, [Def.new("foo")] of ASTNode)
    it_parses "class Foo < Bar; end", ClassDef.new("Foo".path, superclass: "Bar".path)
    it_parses "class Foo(T); end", ClassDef.new("Foo".path, type_vars: ["T"])
    it_parses "class Foo(T1); end", ClassDef.new("Foo".path, type_vars: ["T1"])
    it_parses "class Foo(Type); end", ClassDef.new("Foo".path, type_vars: ["Type"])
    it_parses "abstract class Foo; end", ClassDef.new("Foo".path, abstract: true)
    it_parses "abstract struct Foo; end", ClassDef.new("Foo".path, abstract: true, struct: true)
    assert_syntax_error "class Foo(); end", "must specify at least one type var"

    it_parses "class Foo < self; end", ClassDef.new("Foo".path, superclass: Self.new)

    it_parses "module Foo(*T); end", ModuleDef.new("Foo".path, type_vars: ["T"], splat_index: 0)
    it_parses "class Foo(*T); end", ClassDef.new("Foo".path, type_vars: ["T"], splat_index: 0)
    it_parses "class Foo(T, *U); end", ClassDef.new("Foo".path, type_vars: ["T", "U"], splat_index: 1)
    assert_syntax_error "class Foo(*T, *U); end", "splat type parameter already specified"

    it_parses "x : Foo(A, *B, C)", TypeDeclaration.new("x".var, Generic.new("Foo".path, ["A".path, "B".path.splat, "C".path] of ASTNode))
    it_parses "x : *T -> R", TypeDeclaration.new("x".var, ProcNotation.new(["T".path.splat] of ASTNode, "R".path))
    it_parses "def foo(x : *T -> R); end", Def.new("foo", args: [Arg.new("x", restriction: ProcNotation.new(["T".path.splat] of ASTNode, "R".path))])

    it_parses "foo result : Int32; result", Expressions.new([
      Call.new("foo", TypeDeclaration.new("result".var, "Int32".path)),
      Call.new("result"),
    ] of ASTNode)

    it_parses "foo(x: result : Int32); result", Expressions.new([
      Call.new("foo", named_args: [NamedArgument.new("x", TypeDeclaration.new("result".var, "Int32".path))]),
      Call.new("result"),
    ] of ASTNode)

    it_parses "foo(
        begin
          result : Int32 = 1
          result
        end
      )", Call.new("foo", Expressions.new([
      TypeDeclaration.new("result".var, "Int32".path, 1.int32),
      "result".var,
    ] of ASTNode))

    it_parses "foo(x:
        begin
          result : Int32 = 1
          result
        end
      )", Call.new("foo", named_args: [NamedArgument.new("x", Expressions.new([
      TypeDeclaration.new("result".var, "Int32".path, 1.int32),
      "result".var,
    ] of ASTNode))])

    it_parses "struct Foo; end", ClassDef.new("Foo".path, struct: true)

    it_parses "Foo()", Generic.new("Foo".path, [] of ASTNode)
    it_parses "Foo(T)", Generic.new("Foo".path, ["T".path] of ASTNode)
    it_parses "Foo(T | U)", Generic.new("Foo".path, [Iyi::Union.new(["T".path, "U".path] of ASTNode)] of ASTNode)
    it_parses "Foo(Bar(T | U))", Generic.new("Foo".path, [Generic.new("Bar".path, [Iyi::Union.new(["T".path, "U".path] of ASTNode)] of ASTNode)] of ASTNode)
    it_parses "Foo(Bar())", Generic.new("Foo".path, [Generic.new("Bar".path, [] of ASTNode)] of ASTNode)
    it_parses "Foo(T?)", Generic.new("Foo".path, [Iyi::Union.new(["T".path, Path.global("Nil")] of ASTNode)] of ASTNode)
    it_parses "Foo(1)", Generic.new("Foo".path, [1.int32] of ASTNode)
    it_parses "Foo(T, 1)", Generic.new("Foo".path, ["T".path, 1.int32] of ASTNode)
    it_parses "Foo(T, U, 1)", Generic.new("Foo".path, ["T".path, "U".path, 1.int32] of ASTNode)
    it_parses "Foo(T, 1, U)", Generic.new("Foo".path, ["T".path, 1.int32, "U".path] of ASTNode)
    it_parses "Foo(typeof(1))", Generic.new("Foo".path, [TypeOf.new([1.int32] of ASTNode)] of ASTNode)
    it_parses "Foo(typeof(1), typeof(2))", Generic.new("Foo".path, [TypeOf.new([1.int32] of ASTNode), TypeOf.new([2.int32] of ASTNode)] of ASTNode)
    it_parses "Foo({X, Y})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), ["X".path, "Y".path] of ASTNode)] of ASTNode)
    it_parses "Foo({X, Y,})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), ["X".path, "Y".path] of ASTNode)] of ASTNode)
    it_parses "Foo({*X, *{Y}})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), ["X".path.splat, Generic.new(Path.global("Tuple"), ["Y".path] of ASTNode).splat] of ASTNode)] of ASTNode)
    it_parses "Foo({->})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), [ProcNotation.new] of ASTNode)] of ASTNode)
    it_parses "Foo({String, ->})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), ["String".path, ProcNotation.new] of ASTNode)] of ASTNode)
    it_parses "Foo({String, ->, ->})", Generic.new("Foo".path, [Generic.new(Path.global("Tuple"), ["String".path, ProcNotation.new, ProcNotation.new] of ASTNode)] of ASTNode)
    it_parses "[] of {String, ->}", ArrayLiteral.new([] of ASTNode, Generic.new(Path.global("Tuple"), ["String".path, ProcNotation.new] of ASTNode))
    it_parses "x([] of Foo, Bar.new)", Call.new("x", ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new("Bar".path, "new"))

    context "a constant after an `of` literal is the next argument (#321)" do
      it_parses "x({} of Foo => Bar, BAZ)", Call.new("x", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), "BAZ".path)
      it_parses "x([] of Foo, BAZ)", Call.new("x", ArrayLiteral.new([] of ASTNode, "Foo".path), "BAZ".path)
      it_parses "x([1] of Foo, BAZ)", Call.new("x", ArrayLiteral.new([1.int32] of ASTNode, "Foo".path), "BAZ".path)
      it_parses "x({1 => 2} of Foo => Bar, BAZ)", Call.new("x", HashLiteral.new([HashLiteral::Entry.new(1.int32, 2.int32)], of: HashLiteral::Entry.new("Foo".path, "Bar".path)), "BAZ".path)
      it_parses "x({} of Foo => Bar, Baz::QUX)", Call.new("x", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), Path.new(%w[Baz QUX]))
      it_parses "x({} of Foo => Bar, ::BAZ)", Call.new("x", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), Path.global("BAZ"))
      it_parses "x({} of Foo => Bar, Baz(Int32, Qux))", Call.new("x", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), Generic.new("Baz".path, ["Int32".path, "Qux".path] of ASTNode))
      it_parses "x({} of Foo => Bar, BAZ, QUX)", Call.new("x", [HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), "BAZ".path, "QUX".path] of ASTNode)
      it_parses "x({} of Foo => Bar, extra: BAZ)", Call.new("x", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), named_args: [NamedArgument.new("extra", "BAZ".path)])
      it_parses "[{} of Foo => Bar, BAZ]", ArrayLiteral.new([HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, "Bar".path)), "BAZ".path] of ASTNode)
      it_parses "{[] of Foo, BAZ}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), "BAZ".path] of ASTNode)
      it_parses "x([] of Foo, BAZ) do\nend", Call.new("x", [ArrayLiteral.new([] of ASTNode, "Foo".path), "BAZ".path] of ASTNode, block: Block.new)

      # A list `->` ends is a proc type's inputs, as before.
      it_parses "{} of Foo => Bar, Baz -> Qux", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, ProcNotation.new(["Bar".path, "Baz".path] of ASTNode, "Qux".path)))
      it_parses "{} of Foo => Bar,\n  Baz -> Qux", HashLiteral.new(of: HashLiteral::Entry.new("Foo".path, ProcNotation.new(["Bar".path, "Baz".path] of ASTNode, "Qux".path)))
      it_parses "[] of Foo, Bar ->", ArrayLiteral.new([] of ASTNode, ProcNotation.new(["Foo".path, "Bar".path] of ASTNode))
      it_parses "x([] of Foo, Bar(Baz, Qux)? -> Nil, BAZ)", Call.new("x", ArrayLiteral.new([] of ASTNode, ProcNotation.new(["Foo".path, Iyi::Union.new([Generic.new("Bar".path, ["Baz".path, "Qux".path] of ASTNode), Path.global("Nil")] of ASTNode)] of ASTNode, "Nil".path)), "BAZ".path)
      it_parses "x = [] of Foo, Bar |\n  Baz -> Nil", Assign.new("x".var, ArrayLiteral.new([] of ASTNode, ProcNotation.new(["Foo".path, Iyi::Union.new(["Bar".path, "Baz".path] of ASTNode)] of ASTNode, "Nil".path)))
      it_parses %(x([] of Foo, typeof("a") -> Nil)), Call.new("x", ArrayLiteral.new([] of ASTNode, ProcNotation.new(["Foo".path, TypeOf.new([StringLiteral.new("a")] of ASTNode)] of ASTNode, "Nil".path)))
      it_parses %(x([] of Foo, Bar(typeof("s\#{1}")), Baz -> Nil)), Call.new("x", ArrayLiteral.new([] of ASTNode, ProcNotation.new(["Foo".path, Generic.new("Bar".path, [TypeOf.new([StringInterpolation.new([StringLiteral.new("s"), 1.int32] of ASTNode)] of ASTNode)] of ASTNode), "Baz".path] of ASTNode, "Nil".path)))

      # The same after `uninitialized` and in a type declaration.
      it_parses "x(y = uninitialized Foo, BAZ)", Call.new("x", UninitializedVar.new("y".var, "Foo".path), "BAZ".path)
      it_parses "x(y : Foo, BAZ)", Call.new("x", TypeDeclaration.new("y".var, "Foo".path), "BAZ".path)
      it_parses "y = uninitialized Foo, Bar -> Nil", UninitializedVar.new("y".var, ProcNotation.new(["Foo".path, "Bar".path] of ASTNode, "Nil".path))
      it_parses "y : Foo, Bar -> Nil", TypeDeclaration.new("y".var, ProcNotation.new(["Foo".path, "Bar".path] of ASTNode, "Nil".path))
    end

    context "calls with blocks within index operator (#12818)" do
      it_parses "foo[bar { 1 }]", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
      it_parses "foo.[bar { 1 }]", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
      it_parses "foo.[](bar { 1 })", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
      it_parses "foo[bar do; 1; end]", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
      it_parses "foo.[bar do; 1; end]", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
      it_parses "foo.[](bar do; 1; end)", Call.new("foo".call, "[]", Call.new("bar", block: Block.new(body: 1.int32)))
    end

    it_parses "Foo(x: U)", Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("x", "U".path)])
    it_parses "Foo(x: U, y: V)", Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("x", "U".path), NamedArgument.new("y", "V".path)])
    it_parses "Foo(X: U, Y: V)", Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("X", "U".path), NamedArgument.new("Y", "V".path)])
    assert_syntax_error "Foo(T, x: U)"
    assert_syntax_error "Foo(x: T y: U)"
    assert_syntax_error "Foo(\"\": T)", "named argument cannot have an empty name"

    it_parses %(Foo("foo bar": U)), Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("foo bar", "U".path)])
    it_parses %(Foo("foo": U, "bar": V)), Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("foo", "U".path), NamedArgument.new("bar", "V".path)])

    it_parses "Foo({x: X})", Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("x", "X".path)])] of ASTNode)
    it_parses "Foo({x: X, y: Y})", Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("x", "X".path), NamedArgument.new("y", "Y".path)])] of ASTNode)
    it_parses "Foo({X: X, Y: Y})", Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("X", "X".path), NamedArgument.new("Y", "Y".path)])] of ASTNode)
    it_parses "Foo(T, {x: X})", Generic.new("Foo".path, ["T".path, Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("x", "X".path)])] of ASTNode)
    it_parses "Foo({x: X, typeof: Y})", Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("x", "X".path), NamedArgument.new("typeof", "Y".path)])] of ASTNode)
    assert_syntax_error "Foo({x: X, x: Y})", "duplicated key: x"

    it_parses %(Foo({"foo bar": X})), Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("foo bar", "X".path)])] of ASTNode)
    it_parses %(Foo({"foo": X, "bar": Y})), Generic.new("Foo".path, [Generic.new(Path.global("NamedTuple"), [] of ASTNode, named_args: [NamedArgument.new("foo", "X".path), NamedArgument.new("bar", "Y".path)])] of ASTNode)

    it_parses %(Foo{"x" => "y"}), HashLiteral.new([HashLiteral::Entry.new("x".string, "y".string)], name: "Foo".path)
    it_parses %(::Foo{"x" => "y"}), HashLiteral.new([HashLiteral::Entry.new("x".string, "y".string)], name: Path.global("Foo"))

    it_parses "Foo(*T)", Generic.new("Foo".path, ["T".path.splat] of ASTNode)

    it_parses "Foo(X, sizeof(Int32))", Generic.new("Foo".path, ["X".path, SizeOf.new("Int32".path)] of ASTNode)
    it_parses "Foo(X, instance_sizeof(Int32))", Generic.new("Foo".path, ["X".path, InstanceSizeOf.new("Int32".path)] of ASTNode)
    it_parses "Foo(X, alignof(Int32))", Generic.new("Foo".path, ["X".path, AlignOf.new("Int32".path)] of ASTNode)
    it_parses "Foo(X, instance_alignof(Int32))", Generic.new("Foo".path, ["X".path, InstanceAlignOf.new("Int32".path)] of ASTNode)
    it_parses "Foo(X, offsetof(Foo, @a))", Generic.new("Foo".path, ["X".path, OffsetOf.new("Foo".path, "@a".instance_var)] of ASTNode)

    it_parses "Foo(\n)", Generic.new("Foo".path, [] of ASTNode)
    it_parses "Foo(\nT\n)", Generic.new("Foo".path, ["T".path] of ASTNode)
    it_parses "Foo(\nT,\nU,\n)", Generic.new("Foo".path, ["T".path, "U".path] of ASTNode)
    it_parses "Foo(\nx:\nT,\ny:\nU,\n)", Generic.new("Foo".path, [] of ASTNode, named_args: [NamedArgument.new("x", "T".path), NamedArgument.new("y", "U".path)])

    it_parses "module Foo; end", ModuleDef.new("Foo".path)
    it_parses "module Foo\ndef foo; end; end", ModuleDef.new("Foo".path, [Def.new("foo")] of ASTNode)
    it_parses "module Foo(T); end", ModuleDef.new("Foo".path, type_vars: ["T"])

    it_parses "while true; end;", While.new(true.bool)
    it_parses "while true; 1; end;", While.new(true.bool, 1.int32)

    it_parses "until true; end;", Until.new(true.bool)
    it_parses "until true; 1; end;", Until.new(true.bool, 1.int32)

    it_parses "foo do; 1; end", Call.new("foo", block: Block.new(body: 1.int32))
    it_parses "foo do |a|; 1; end", Call.new("foo", block: Block.new(["a".var], 1.int32))

    it_parses "foo { 1 }", Call.new("foo", block: Block.new(body: 1.int32))
    it_parses "foo { |a| 1 }", Call.new("foo", block: Block.new(["a".var], 1.int32))
    it_parses "foo { |a, b| 1 }", Call.new("foo", block: Block.new(["a".var, "b".var], 1.int32))
    it_parses "foo { |a, b, | 1 }", Call.new("foo", block: Block.new(["a".var, "b".var], 1.int32))
    it_parses "1.foo do; 1; end", Call.new(1.int32, "foo", block: Block.new(body: 1.int32))
    it_parses "a b() {}", Call.new("a", Call.new("b", block: Block.new))

    assert_syntax_error "foo(&block) {}"

    it_parses "foo { |a, (b, c), (d, e)| a; b; c; d; e }", Call.new("foo",
      block: Block.new(
        ["a".var, "".var, "".var],
        Expressions.new([
          "a".var,
          "b".var,
          "c".var,
          "d".var,
          "e".var,
        ] of ASTNode),
        unpacks: {
          1 => Expressions.new(["b".var, "c".var] of ASTNode),
          2 => Expressions.new(["d".var, "e".var] of ASTNode),
        },
      ),
    )

    it_parses "foo { |(_, c)| c }", Call.new("foo",
      block: Block.new(["".var],
        "c".var,
        unpacks: {0 => Expressions.new([Underscore.new, "c".var] of ASTNode)},
      )
    )

    it_parses "foo { |(_, c, )| c }", Call.new("foo",
      block: Block.new(["".var],
        "c".var,
        unpacks: {0 => Expressions.new([Underscore.new, "c".var] of ASTNode)},
      )
    )

    it_parses "foo { |(a, (b, (c, d)))| }", Call.new("foo",
      block: Block.new(
        ["".var],
        Nop.new,
        unpacks: {
          0 => Expressions.new([
            "a".var,
            Expressions.new([
              "b".var,
              Expressions.new([
                "c".var,
                "d".var,
              ] of ASTNode),
            ]),
          ]),
        },
      ),
    )

    it_parses "foo { |(a, *b, c)| }", Call.new("foo",
      block: Block.new(
        ["".var],
        Nop.new,
        unpacks: {
          0 => Expressions.new([
            "a".var,
            Splat.new("b".var),
            "c".var,
          ]),
        },
      ),
    )

    assert_syntax_error "foo { |a b| }", "expecting ',' or '|', not b"
    assert_syntax_error "foo { |(a b)| }", "expecting ',' or ')', not b"

    it_parses "1 ? 2 : 3", If.new(1.int32, 2.int32, 3.int32)
    it_parses "1 ? a : b", If.new(1.int32, "a".call, "b".call)
    it_parses "1 ? a : b ? c : 3", If.new(1.int32, "a".call, If.new("b".call, "c".call, 3.int32))
    it_parses "a ? 1 : b ? 2 : c ? 3 : 0", If.new("a".call, 1.int32, If.new("b".call, 2.int32, If.new("c".call, 3.int32, 0.int32)))
    it_parses "a ? 1
              : b", If.new("a".call, 1.int32, "b".call)
    it_parses "a ? 1 :
              b ? 2 :
              c ? 3
              : 0", If.new("a".call, 1.int32, If.new("b".call, 2.int32, If.new("c".call, 3.int32, 0.int32)))
    it_parses "a ? 1
              : b ? 2
              : c ? 3
              : 0", If.new("a".call, 1.int32, If.new("b".call, 2.int32, If.new("c".call, 3.int32, 0.int32)))
    it_parses "a ?
              b ? b1 : b2
              : c ? 3
              : 0", If.new("a".call, If.new("b".call, "b1".call, "b2".call), If.new("c".call, 3.int32, 0.int32))

    it_parses "1 if 3", If.new(3.int32, 1.int32)
    it_parses "1 unless 3", Unless.new(3.int32, 1.int32)
    it_parses "r = 1; r.x += 2", [Assign.new("r".var, 1.int32), OpAssign.new(Call.new("r".var, "x"), "+", 2.int32)] of ASTNode

    it_parses "foo if 3", If.new(3.int32, "foo".call)
    it_parses "foo unless 3", Unless.new(3.int32, "foo".call)

    it_parses "a = 1; a += 10 if a += 20", [Assign.new("a".var, 1.int32), If.new(OpAssign.new("a".var, "+", 20.int32), OpAssign.new("a".var, "+", 10.int32))]
    it_parses "puts a if true", If.new(true.bool, Call.new("puts", "a".call))
    it_parses "puts ::foo", Call.new("puts", Call.new("foo", global: true))

    it_parses "puts __FILE__", Call.new("puts", "/foo/bar/baz.cr".string)
    it_parses "puts __DIR__", Call.new("puts", "/foo/bar".string)
    it_parses "puts __LINE__", Call.new("puts", 1.int32)
    it_parses "puts _", Call.new("puts", Underscore.new)

    it_parses "x = 2; foo do bar x end", [Assign.new("x".var, 2.int32), Call.new("foo", block: Block.new(body: Call.new("bar", "x".var)))] of ASTNode

    { {"break", Break}, {"return", Return}, {"next", Next} }.each do |(keyword, klass)|
      it_parses "#{keyword}", klass.new
      it_parses "#{keyword};", klass.new
      it_parses "#{keyword} 1", klass.new(1.int32)
      it_parses "#{keyword} 1, 2", klass.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode))
      it_parses "#{keyword} {1, 2}", klass.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode))
      it_parses "#{keyword} {1 => 2}", klass.new(HashLiteral.new([HashLiteral::Entry.new(1.int32, 2.int32)]))
      it_parses "#{keyword} 1 if true", If.new(true.bool, klass.new(1.int32))
      it_parses "#{keyword} if true", If.new(true.bool, klass.new)

      it_parses "#{keyword} *1", klass.new(TupleLiteral.new([1.int32.splat] of ASTNode))
      it_parses "#{keyword} *1, 2", klass.new(TupleLiteral.new([1.int32.splat, 2.int32]))
      it_parses "#{keyword} 1, *2", klass.new(TupleLiteral.new([1.int32, 2.int32.splat]))
      it_parses "#{keyword} *{1, 2}", klass.new(TupleLiteral.new([TupleLiteral.new([1.int32, 2.int32] of ASTNode).splat] of ASTNode))

      assert_syntax_error "a = #{keyword}", "void value expression"
      assert_syntax_error "a = 1; a += #{keyword}", "void value expression"
      assert_syntax_error "yield #{keyword}", "void value expression"
      assert_syntax_error "foo(#{keyword})", "void value expression"
      assert_syntax_error "foo[#{keyword}]", "void value expression"
      assert_syntax_error "foo[1] = #{keyword}", "void value expression"
      assert_syntax_error "if #{keyword}; end", "void value expression"
      assert_syntax_error "unless #{keyword}; end", "void value expression"
      assert_syntax_error "while #{keyword}; end", "void value expression"
      assert_syntax_error "until #{keyword}; end", "void value expression"
      assert_syntax_error "1 if #{keyword}", "void value expression"
      assert_syntax_error "1 unless #{keyword}", "void value expression"
      assert_syntax_error "#{keyword}.foo", "void value expression"
      assert_syntax_error "#{keyword}.as(Int32)", "void value expression"
      assert_syntax_error "#{keyword}[]", "void value expression"
      assert_syntax_error "#{keyword}[0]", "void value expression"
      assert_syntax_error "#{keyword}[0]= 1", "void value expression"
      assert_syntax_error "#{keyword} .. 1", "void value expression"
      assert_syntax_error "#{keyword} ... 1", "void value expression"
      assert_syntax_error "1 .. #{keyword}", "void value expression"
      assert_syntax_error "1 ... #{keyword}", "void value expression"
      assert_syntax_error "#{keyword} ? 1 : 2", "void value expression"
      assert_syntax_error "+#{keyword}", "void value expression"
      assert_syntax_error "#{keyword} << 1", "void value expression"
      assert_syntax_error "#{keyword} < 1", "void value expression"
      assert_syntax_error "#{keyword} <= 1", "void value expression"
      assert_syntax_error "#{keyword} == 1", "void value expression"
      assert_syntax_error "#{keyword} >> 1", "void value expression"
      assert_syntax_error "#{keyword} > 1", "void value expression"
      assert_syntax_error "#{keyword} >= 1", "void value expression"
      assert_syntax_error "#{keyword} + 1", "void value expression"
      assert_syntax_error "#{keyword} - 1", "void value expression"
      assert_syntax_error "#{keyword} * 1", "void value expression"
      assert_syntax_error "#{keyword} / 1", "void value expression"
      assert_syntax_error "#{keyword} // 1", "void value expression"
      assert_syntax_error "#{keyword} % 1", "void value expression"
      assert_syntax_error "#{keyword} | 1", "void value expression"
      assert_syntax_error "#{keyword} & 1", "void value expression"
      assert_syntax_error "#{keyword} ^ 1", "void value expression"
      assert_syntax_error "#{keyword} ** 1", "void value expression"
      assert_syntax_error "#{keyword} === 1", "void value expression"
      assert_syntax_error "#{keyword} &+ 1", "void value expression"
      assert_syntax_error "#{keyword} &- 1", "void value expression"
      assert_syntax_error "#{keyword} &* 1", "void value expression"
      assert_syntax_error "#{keyword} &** 1", "void value expression"
      assert_syntax_error "case #{keyword}; when 1; end; end", "void value expression"
      assert_syntax_error "case 1; when #{keyword}; end; end", "void value expression"
    end

    assert_syntax_error "break when true"

    it_parses "yield", Yield.new
    it_parses "yield;", Yield.new
    it_parses "yield 1", Yield.new([1.int32] of ASTNode)
    it_parses "yield 1 if true", If.new(true.bool, Yield.new([1.int32] of ASTNode))
    it_parses "yield if true", If.new(true.bool, Yield.new)

    it_parses "Int", "Int".path

    it_parses "Int[]", Call.new("Int".path, "[]")
    it_parses "def []; end", Def.new("[]")
    it_parses "def []?; end", Def.new("[]?")
    it_parses "def []=(value); end", Def.new("[]=", ["value".arg])
    it_parses "def self.[]; end", Def.new("[]", receiver: "self".var)
    it_parses "def self.[]?; end", Def.new("[]?", receiver: "self".var)

    it_parses "Int[8]", Call.new("Int".path, "[]", 8.int32)
    it_parses "Int[8, 4]", Call.new("Int".path, "[]", 8.int32, 4.int32)
    it_parses "Int[8, 4,]", Call.new("Int".path, "[]", 8.int32, 4.int32)
    it_parses "Int[8]?", Call.new("Int".path, "[]?", 8.int32)
    it_parses "x[0] ? 1 : 0", If.new(Call.new("x".call, "[]", 0.int32), 1.int32, 0.int32)

    it_parses "def [](x); end", Def.new("[]", ["x".arg])

    it_parses "foo[0] = 1", Call.new("foo".call, "[]=", 0.int32, 1.int32)
    it_parses "foo[0] = 1 if 2", If.new(2.int32, Call.new("foo".call, "[]=", 0.int32, 1.int32))

    it_parses "begin; 1; end;", Expressions.new([1.int32] of ASTNode)
    it_parses "begin; 1; 2; 3; end;", Expressions.new([1.int32, 2.int32, 3.int32] of ASTNode)

    it_parses "self", "self".var

    it_parses "@foo", "@foo".instance_var
    it_parses "@foo = 1", Assign.new("@foo".instance_var, 1.int32)
    it_parses "-@foo", Call.new("@foo".instance_var, "-")

    it_parses "var.@foo", ReadInstanceVar.new("var".call, "@foo")
    it_parses "var.@foo.@bar", ReadInstanceVar.new(ReadInstanceVar.new("var".call, "@foo"), "@bar")

    it_parses "@@foo", "@@foo".class_var
    it_parses "@@foo = 1", Assign.new("@@foo".class_var, 1.int32)
    it_parses "-@@foo", Call.new("@@foo".class_var, "-")

    it_parses "call @foo.bar", Call.new("call", Call.new("@foo".instance_var, "bar"))
    it_parses "call \"foo\"", Call.new("call", "foo".string)

    it_parses "def foo; end; if false; 1; else; 2; end", [Def.new("foo", [] of Arg), If.new(false.bool, 1.int32, 2.int32)]

    it_parses "A.new(\"x\", B.new(\"y\"))", Call.new("A".path, "new", "x".string, Call.new("B".path, "new", "y".string))

    it_parses "foo [1]", Call.new("foo", ([1.int32] of ASTNode).array)
    it_parses "foo.bar [1]", Call.new("foo".call, "bar", ([1.int32] of ASTNode).array)

    it_parses "class Foo; end\nwhile true; end", [ClassDef.new("Foo".path), While.new(true.bool)]
    it_parses "while true; end\nif true; end", [While.new(true.bool), If.new(true.bool)]
    it_parses "(1)\nif true; end", [Expressions.new([1.int32] of ASTNode), If.new(true.bool)]
    it_parses "begin\n1\nend\nif true; end", [Expressions.new([1.int32] of ASTNode), If.new(true.bool)]

    it_parses "Foo::Bar", ["Foo", "Bar"].path

    it_parses "lib LibC\nend", LibDef.new("LibC".path)
    it_parses "lib LibC\nfun getchar\nend", LibDef.new("LibC".path, [FunDef.new("getchar")] of ASTNode)
    it_parses "lib LibC\nfun getchar(...)\nend", LibDef.new("LibC".path, [FunDef.new("getchar", varargs: true)] of ASTNode)
    it_parses "lib LibC\nfun getchar : Int\nend", LibDef.new("LibC".path, [FunDef.new("getchar", return_type: "Int".path)] of ASTNode)
    it_parses "lib LibC\nfun getchar : (->)?\nend", LibDef.new("LibC".path, [FunDef.new("getchar", return_type: Iyi::Union.new([Iyi::Union.parens(ProcNotation.new), "Nil".path(true)] of ASTNode))] of ASTNode)
    it_parses "lib LibC\nfun getchar : ((->))?\nend", LibDef.new("LibC".path, [FunDef.new("getchar", return_type: Iyi::Union.new([Iyi::Union.parens(Iyi::Union.parens(ProcNotation.new)), "Nil".path(true)] of ASTNode))] of ASTNode)
    it_parses "lib LibC\nfun getchar(Int, Float)\nend", LibDef.new("LibC".path, [FunDef.new("getchar", [Arg.new("", restriction: "Int".path), Arg.new("", restriction: "Float".path)])] of ASTNode)
    it_parses "lib LibC\nfun getchar(a : Int, b : Float)\nend", LibDef.new("LibC".path, [FunDef.new("getchar", [Arg.new("a", restriction: "Int".path), Arg.new("b", restriction: "Float".path)])] of ASTNode)
    it_parses "lib LibC\nfun getchar(a : Int)\nend", LibDef.new("LibC".path, [FunDef.new("getchar", [Arg.new("a", restriction: "Int".path)])] of ASTNode)
    it_parses "lib LibC\nfun getchar(a : Int, b : Float) : Int\nend", LibDef.new("LibC".path, [FunDef.new("getchar", [Arg.new("a", restriction: "Int".path), Arg.new("b", restriction: "Float".path)], "Int".path)] of ASTNode)
    it_parses "lib LibC; fun getchar(a : Int, b : Float) : Int; end", LibDef.new("LibC".path, [FunDef.new("getchar", [Arg.new("a", restriction: "Int".path), Arg.new("b", restriction: "Float".path)], "Int".path)] of ASTNode)
    it_parses "lib LibC; fun foo(a : Int*); end", LibDef.new("LibC".path, [FunDef.new("foo", [Arg.new("a", restriction: "Int".path.pointer_of)])] of ASTNode)
    it_parses "lib LibC; fun foo(a : Int**); end", LibDef.new("LibC".path, [FunDef.new("foo", [Arg.new("a", restriction: "Int".path.pointer_of.pointer_of)])] of ASTNode)
    it_parses "lib LibC; fun foo : Int*; end", LibDef.new("LibC".path, [FunDef.new("foo", return_type: "Int".path.pointer_of)] of ASTNode)
    it_parses "lib LibC; fun foo : Int**; end", LibDef.new("LibC".path, [FunDef.new("foo", return_type: "Int".path.pointer_of.pointer_of)] of ASTNode)
    it_parses "lib LibC; fun foo(a : ::B, ::C -> ::D); end", LibDef.new("LibC".path, [FunDef.new("foo", [Arg.new("a", restriction: ProcNotation.new([Path.global("B"), Path.global("C")] of ASTNode, Path.global("D")))])] of ASTNode)
    it_parses "lib LibC; type A = B; end", LibDef.new("LibC".path, [TypeDef.new("A", "B".path)] of ASTNode)
    it_parses "lib LibC; type A = B*; end", LibDef.new("LibC".path, [TypeDef.new("A", "B".path.pointer_of)] of ASTNode)
    it_parses "lib LibC; type A = B**; end", LibDef.new("LibC".path, [TypeDef.new("A", "B".path.pointer_of.pointer_of)] of ASTNode)
    it_parses "lib LibC; type A = B.class; end", LibDef.new("LibC".path, [TypeDef.new("A", Metaclass.new("B".path))] of ASTNode)
    it_parses "lib LibC; struct Foo; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo")] of ASTNode)
    it_parses "lib LibC; struct Foo; x : Int; y : Float; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", [TypeDeclaration.new("x".var, "Int".path), TypeDeclaration.new("y".var, "Float".path)] of ASTNode)] of ASTNode)
    it_parses "lib LibC; struct Foo; x : Int*; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", Expressions.from(TypeDeclaration.new("x".var, "Int".path.pointer_of)))] of ASTNode)
    it_parses "lib LibC; struct Foo; x : Int**; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", Expressions.from(TypeDeclaration.new("x".var, "Int".path.pointer_of.pointer_of)))] of ASTNode)
    it_parses "lib LibC; struct Foo; x, y, z : Int; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", [TypeDeclaration.new("x".var, "Int".path), TypeDeclaration.new("y".var, "Int".path), TypeDeclaration.new("z".var, "Int".path)] of ASTNode)] of ASTNode)
    it_parses "lib LibC; union Foo; end end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", union: true)] of ASTNode)
    it_parses "lib LibC; enum Foo; A\nB; C\nD = 1; end end", LibDef.new("LibC".path, [EnumDef.new("Foo".path, [Arg.new("A"), Arg.new("B"), Arg.new("C"), Arg.new("D", 1.int32)] of ASTNode)] of ASTNode)
    it_parses "lib LibC; enum Foo; A = 1; B; end end", LibDef.new("LibC".path, [EnumDef.new("Foo".path, [Arg.new("A", 1.int32), Arg.new("B")] of ASTNode)] of ASTNode)
    it_parses "lib LibC; Foo = 1; end", LibDef.new("LibC".path, [Assign.new("Foo".path, 1.int32)] of ASTNode)
    it_parses "lib LibC\nfun getch = GetChar\nend", LibDef.new("LibC".path, [FunDef.new("getch", real_name: "GetChar")] of ASTNode)
    it_parses %(lib LibC\nfun getch = "get.char"\nend), LibDef.new("LibC".path, [FunDef.new("getch", real_name: "get.char")] of ASTNode)
    it_parses %(lib LibC\nfun getch = "get.char" : Int32\nend), LibDef.new("LibC".path, [FunDef.new("getch", return_type: "Int32".path, real_name: "get.char")] of ASTNode)
    it_parses %(lib LibC\nfun getch = "get.char"(x : Int32)\nend), LibDef.new("LibC".path, [FunDef.new("getch", [Arg.new("x", restriction: "Int32".path)], real_name: "get.char")] of ASTNode)
    it_parses "lib LibC\n$errno : Int32\n$errno2 : Int32\nend", LibDef.new("LibC".path, [ExternalVar.new("errno", "Int32".path), ExternalVar.new("errno2", "Int32".path)] of ASTNode)
    it_parses "lib LibC\n$errno : B, C -> D\nend", LibDef.new("LibC".path, [ExternalVar.new("errno", ProcNotation.new(["B".path, "C".path] of ASTNode, "D".path))] of ASTNode)
    it_parses "lib LibC\n$errno = Foo : Int32\nend", LibDef.new("LibC".path, [ExternalVar.new("errno", "Int32".path, "Foo")] of ASTNode)
    it_parses "lib LibC\nalias Foo = Bar\nend", LibDef.new("LibC".path, [Alias.new("Foo".path, "Bar".path)] of ASTNode)
    it_parses "lib LibC; struct Foo; include Bar; end; end", LibDef.new("LibC".path, [CStructOrUnionDef.new("Foo", Include.new("Bar".path))] of ASTNode)

    it_parses "lib LibC\nfun SomeFun\nend", LibDef.new("LibC".path, [FunDef.new("SomeFun")] of ASTNode)

    it_parses "lib Foo::Bar\nend", LibDef.new(Path.new("Foo", "Bar"))

    it_parses "fun foo(x : Int32) : Int64\nx\nend", FunDef.new("foo", [Arg.new("x", restriction: "Int32".path)], "Int64".path, body: "x".var)
    assert_syntax_error "fun foo(Int32); end", "top-level fun parameter must have a name"
    assert_syntax_error "fun Foo : Int64\nend"

    it_parses "lib LibC; {{ 1 }}; end", LibDef.new("LibC".path, body: [MacroExpression.new(1.int32)] of ASTNode)
    it_parses "lib LibC; {% if 1 %}2{% end %}; end", LibDef.new("LibC".path, body: [MacroIf.new(1.int32, MacroLiteral.new("2"))] of ASTNode)

    it_parses "lib LibC; struct Foo; {{ 1 }}; end; end", LibDef.new("LibC".path, body: CStructOrUnionDef.new("Foo", Expressions.from([MacroExpression.new(1.int32)] of ASTNode)))
    it_parses "lib LibC; struct Foo; {% if 1 %}2{% end %}; end; end", LibDef.new("LibC".path, body: CStructOrUnionDef.new("Foo", Expressions.from([MacroIf.new(1.int32, MacroLiteral.new("2"))] of ASTNode)))

    it_parses "1 .. 2", RangeLiteral.new(1.int32, 2.int32, false)
    it_parses "1 ... 2", RangeLiteral.new(1.int32, 2.int32, true)
    it_parses "(1 .. )", Expressions.new([RangeLiteral.new(1.int32, Nop.new, false)] of ASTNode)
    it_parses "(1 ... )", Expressions.new([RangeLiteral.new(1.int32, Nop.new, true)] of ASTNode)
    it_parses "foo(1.., 2)", Call.new("foo", [RangeLiteral.new(1.int32, Nop.new, false), 2.int32] of ASTNode)
    it_parses "1..;", RangeLiteral.new(1.int32, Nop.new, false)
    it_parses "1..\n2..", Expressions.new([RangeLiteral.new(1.int32, Nop.new, false), RangeLiteral.new(2.int32, Nop.new, false)] of ASTNode)
    it_parses "{1.. => 2};", HashLiteral.new([HashLiteral::Entry.new(RangeLiteral.new(1.int32, Nop.new, false), 2.int32)])
    it_parses "..2", RangeLiteral.new(Nop.new, 2.int32, false)
    it_parses "...2", RangeLiteral.new(Nop.new, 2.int32, true)
    it_parses "foo..2", RangeLiteral.new("foo".call, 2.int32, false)
    it_parses "foo ..2", RangeLiteral.new("foo".call, 2.int32, false)
    it_parses "foo(..2)", Call.new("foo", RangeLiteral.new(Nop.new, 2.int32, false))
    it_parses "x[..2]", Call.new("x".call, "[]", RangeLiteral.new(Nop.new, 2.int32, false))
    it_parses "x[1, ..2]", Call.new("x".call, "[]", [1.int32, RangeLiteral.new(Nop.new, 2.int32, false)] of ASTNode)
    it_parses "{..2}", TupleLiteral.new([RangeLiteral.new(Nop.new, 2.int32, false)] of ASTNode)
    it_parses "[..2]", ArrayLiteral.new([RangeLiteral.new(Nop.new, 2.int32, false)] of ASTNode)

    it_parses "A = 1", Assign.new("A".path, 1.int32)

    it_parses "puts %w(one two)", Call.new("puts", (["one".string, "two".string] of ASTNode).array_of(Path.global("String")))
    it_parses "puts %w{one two}", Call.new("puts", (["one".string, "two".string] of ASTNode).array_of(Path.global("String")))
    it_parses "puts %i(one two)", Call.new("puts", (["one".symbol, "two".symbol] of ASTNode).array_of(Path.global("Symbol")))
    it_parses "puts {{1}}", Call.new("puts", MacroExpression.new(1.int32))
    it_parses "puts {{\n1\n}}", Call.new("puts", MacroExpression.new(1.int32))
    it_parses "puts {{*1}}", Call.new("puts", MacroExpression.new(1.int32.splat))
    it_parses "puts {{**1}}", Call.new("puts", MacroExpression.new(DoubleSplat.new(1.int32)))
    it_parses "{{a = 1 if 2}}", MacroExpression.new(If.new(2.int32, Assign.new("a".var, 1.int32)))
    it_parses "{% a = 1 %}", MacroExpression.new(Assign.new("a".var, 1.int32), output: false)
    it_parses "{%\na = 1\n%}", MacroExpression.new(Assign.new("a".var, 1.int32), output: false)
    it_parses "{% a = 1 if 2 %}", MacroExpression.new(If.new(2.int32, Assign.new("a".var, 1.int32)), output: false)
    it_parses "{% if 1; 2; end %}", MacroExpression.new(If.new(1.int32, 2.int32), output: false)
    it_parses "{%\nif 1; 2; end\n%}", MacroExpression.new(If.new(1.int32, 2.int32), output: false)
    it_parses "{% if 1\n  x\nend %}", MacroExpression.new(If.new(1.int32, "x".var), output: false)
    it_parses "{% x if 1 %}", MacroExpression.new(If.new(1.int32, "x".var), output: false)
    it_parses "{% unless 1; 2; end %}", MacroExpression.new(Unless.new(1.int32, 2.int32, Nop.new), output: false)
    it_parses "{% unless 1; 2; else 3; end %}", MacroExpression.new(Unless.new(1.int32, 2.int32, 3.int32), output: false)
    it_parses "{% unless 1\n  x\nend %}", MacroExpression.new(Unless.new(1.int32, "x".var), output: false)
    it_parses "{% x unless 1 %}", MacroExpression.new(Unless.new(1.int32, "x".var), output: false)
    it_parses "{%\n1\n2\n3\n%}", MacroExpression.new(Expressions.new([1.int32, 2.int32, 3.int32] of ASTNode), output: false)

    assert_syntax_error "{% unless 1; 2; elsif 3; 4; end %}"
    assert_syntax_error "{% unless 1 %} 2 {% elsif 3 %} 3 {% end %}"

    it_parses "{% if 1; 2; end; %}", MacroExpression.new(If.new(1.int32, 2.int32), output: false)
    it_parses "{% if 1; 2; end; 3 %}", MacroExpression.new(Expressions.new([If.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{%\nif 1; 2; end; 3\n%}", MacroExpression.new(Expressions.new([If.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{% 2 if 1; 3 %}", MacroExpression.new(Expressions.new([If.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{%\n2 if 1; 3\n%}", MacroExpression.new(Expressions.new([If.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{% if 1; 2; elsif 3; 4; else; 5; end; 6 %}", MacroExpression.new(Expressions.new([If.new(1.int32, 2.int32, If.new(3.int32, 4.int32, 5.int32)), 6.int32]), output: false)

    it_parses "{% unless 1; 2; end; %}", MacroExpression.new(Unless.new(1.int32, 2.int32), output: false)
    it_parses "{% unless 1; 2; end; 3 %}", MacroExpression.new(Expressions.new([Unless.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{%\nunless 1; 2; end; 3\n%}", MacroExpression.new(Expressions.new([Unless.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{% 2 unless 1; 3 %}", MacroExpression.new(Expressions.new([Unless.new(1.int32, 2.int32), 3.int32]), output: false)
    it_parses "{%\n2 unless 1; 3\n%}", MacroExpression.new(Expressions.new([Unless.new(1.int32, 2.int32), 3.int32]), output: false)

    it_parses "{{ 1 // 2 }}", MacroExpression.new(Expressions.from([Call.new(1.int32, "//", 2.int32)] of ASTNode))
    it_parses "{{ //.options }}", MacroExpression.new(Expressions.from([Call.new(RegexLiteral.new(StringLiteral.new("")), "options")] of ASTNode))

    it_parses "[] of Int", ([] of ASTNode).array_of("Int".path)
    it_parses "[1, 2] of Int", ([1.int32, 2.int32] of ASTNode).array_of("Int".path)

    it_parses "::A::B", Path.global(["A", "B"])

    assert_syntax_error "$foo", "iyi has no global variables", 1, 1

    it_parses "macro foo;end", Macro.new("foo", [] of Arg, Expressions.new)
    it_parses "macro [];end", Macro.new("[]", [] of Arg, Expressions.new)
    it_parses %(macro foo; 1 + 2; end), Macro.new("foo", [] of Arg, Expressions.from([" 1 + 2; ".macro_literal] of ASTNode))
    it_parses %(macro foo(x); 1 + 2; end), Macro.new("foo", ([Arg.new("x")]), Expressions.from([" 1 + 2; ".macro_literal] of ASTNode))
    it_parses %(macro foo(x)\n 1 + 2; end), Macro.new("foo", ([Arg.new("x")]), Expressions.from([" 1 + 2; ".macro_literal] of ASTNode))
    it_parses "macro foo; 1 + 2 {{foo}} 3 + 4; end", Macro.new("foo", [] of Arg, Expressions.from([" 1 + 2 ".macro_literal, MacroExpression.new("foo".var), " 3 + 4; ".macro_literal] of ASTNode))
    it_parses "macro foo; 1 + 2 {{ foo }} 3 + 4; end", Macro.new("foo", [] of Arg, Expressions.from([" 1 + 2 ".macro_literal, MacroExpression.new("foo".var), " 3 + 4; ".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% for x in y %}body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroFor.new(["x".var], "y".var, "body".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% for x, y in z %}body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroFor.new(["x".var, "y".var], "z".var, "body".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% if x %}body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new("x".var, "body".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% if x %}body{% else %}body2{%end%}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new("x".var, "body".macro_literal, "body2".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% if x %}body{% elsif y %}body2{%end%}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new("x".var, "body".macro_literal, MacroIf.new("y".var, "body2".macro_literal)), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% if x %}body{% elsif y %}body2{% else %}body3{%end%}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new("x".var, "body".macro_literal, MacroIf.new("y".var, "body2".macro_literal, "body3".macro_literal)), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% unless x %}body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new("x".var, Nop.new, "body".macro_literal, is_unless: true), "baz;".macro_literal] of ASTNode))

    it_parses "macro foo;bar{% for x in y %}\\  \n   body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroFor.new(["x".var], "y".var, "body".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo;bar{% for x in y %}\\  \n   body{% end %}\\   baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroFor.new(["x".var], "y".var, "body".macro_literal), "baz;".macro_literal] of ASTNode))
    it_parses "macro foo; 1 + 2 {{foo}}\\ 3 + 4; end", Macro.new("foo", [] of Arg, Expressions.from([" 1 + 2 ".macro_literal, MacroExpression.new("foo".var), "3 + 4; ".macro_literal] of ASTNode))

    it_parses "macro foo(\na = 0\n)\nend", Macro.new("foo", [Arg.new("a", default_value: 0.int32)], Expressions.new)

    it_parses "macro foo;{% verbatim do %}1{% foo %}2{% end %};end", Macro.new("foo", [] of Arg, Expressions.from([MacroVerbatim.new(Expressions.from(["1".macro_literal, MacroExpression.new("foo".var, false), "2".macro_literal] of ASTNode)), ";".macro_literal] of ASTNode))

    it_parses "macro foo\n{%\nif 1\n2\nelse\n3\nend\n%}end", Macro.new("foo", body: MacroExpression.new(If.new(1.int32, 2.int32, 3.int32), output: false))

    it_parses "macro foo\neenum\nend", Macro.new("foo", body: Expressions.from(["eenum\n".macro_literal] of ASTNode))
    it_parses "macro foo\n'\\''\nend", Macro.new("foo", body: Expressions.from(["'\\''\n".macro_literal] of ASTNode))
    it_parses "macro foo\n'\\\\'\nend", Macro.new("foo", body: Expressions.from(["'\\\\'\n".macro_literal] of ASTNode))
    it_parses %(macro foo\n"\\'"\nend), Macro.new("foo", body: Expressions.from([%("\\'"\n).macro_literal] of ASTNode))
    it_parses %(macro foo\n"\\\\"\nend), Macro.new("foo", body: Expressions.from([%("\\\\"\n).macro_literal] of ASTNode))

    it_parses "macro foo;bar(end: 1);end", Macro.new("foo", body: Expressions.from(["bar(".macro_literal, "end: 1);".macro_literal] of ASTNode))
    it_parses "def foo;bar(end: 1);end", Def.new("foo", body: Expressions.from([Call.new("bar", named_args: [NamedArgument.new("end", 1.int32)])] of ASTNode))

    # Macros with annotated parameters
    it_parses "macro foo(@[Foo] var);end", Macro.new("foo", ["var".arg(annotations: ["Foo".ann])], Expressions.new)
    it_parses "macro foo(@[Foo] outer inner);end", Macro.new("foo", ["inner".arg(annotations: ["Foo".ann], external_name: "outer")], Expressions.new)
    it_parses "macro foo(@[Foo]  var);end", Macro.new("foo", ["var".arg(annotations: ["Foo".ann])], Expressions.new)
    it_parses "macro foo(a, @[Foo] var);end", Macro.new("foo", ["a".arg, "var".arg(annotations: ["Foo".ann])], Expressions.new)
    it_parses "macro foo(a, @[Foo] &block);end", Macro.new("foo", ["a".arg], Expressions.new, block_arg: "block".arg(annotations: ["Foo".ann]))
    it_parses "macro foo(@[Foo] *args);end", Macro.new("foo", ["args".arg(annotations: ["Foo".ann])], Expressions.new, splat_index: 0)
    it_parses "macro foo(@[Foo] **args);end", Macro.new("foo", body: Expressions.new, double_splat: "args".arg(annotations: ["Foo".ann]))
    it_parses <<-CODE, Macro.new("foo", ["id".arg(annotations: ["Foo".ann]), "name".arg(annotations: ["Bar".ann])], Expressions.new)
      macro foo(
        @[Foo]
        id,
        @[Bar] name
      );end
    CODE

    assert_syntax_error "macro foo; {% foo = 1 }; end"
    assert_syntax_error "macro def foo : String; 1; end"

    it_parses "macro foo=;end", Macro.new("foo=", body: Expressions.new)
    assert_syntax_error "macro Foo;end", "macro can't have a receiver"
    assert_syntax_error "macro foo.bar;end", "macro can't have a receiver"
    assert_syntax_error "macro Foo.bar;end", "macro can't have a receiver"
    assert_syntax_error "macro foo&&;end"
    assert_syntax_error "macro foo"

    describe "operator as macro name" do
      it_parses "macro `;end", Macro.new("`", body: Expressions.new)
      it_parses "macro <<;end", Macro.new("<<", body: Expressions.new)
      it_parses "macro <;end", Macro.new("<", body: Expressions.new)
      it_parses "macro <=;end", Macro.new("<=", body: Expressions.new)
      it_parses "macro ==;end", Macro.new("==", body: Expressions.new)
      it_parses "macro ===;end", Macro.new("===", body: Expressions.new)
      it_parses "macro !=;end", Macro.new("!=", body: Expressions.new)
      it_parses "macro =~;end", Macro.new("=~", body: Expressions.new)
      it_parses "macro !~;end", Macro.new("!~", body: Expressions.new)
      it_parses "macro >>;end", Macro.new(">>", body: Expressions.new)
      it_parses "macro >;end", Macro.new(">", body: Expressions.new)
      it_parses "macro >=;end", Macro.new(">=", body: Expressions.new)
      it_parses "macro +;end", Macro.new("+", body: Expressions.new)
      it_parses "macro -;end", Macro.new("-", body: Expressions.new)
      it_parses "macro *;end", Macro.new("*", body: Expressions.new)
      it_parses "macro /;end", Macro.new("/", body: Expressions.new)
      it_parses "macro //;end", Macro.new("//", body: Expressions.new)
      it_parses "macro ~;end", Macro.new("~", body: Expressions.new)
      it_parses "macro %;end", Macro.new("%", body: Expressions.new)
      it_parses "macro &;end", Macro.new("&", body: Expressions.new)
      it_parses "macro |;end", Macro.new("|", body: Expressions.new)
      it_parses "macro ^;end", Macro.new("^", body: Expressions.new)
      it_parses "macro **;end", Macro.new("**", body: Expressions.new)
      it_parses "macro []?;end", Macro.new("[]?", body: Expressions.new)
      it_parses "macro []=;end", Macro.new("[]=", body: Expressions.new)
      it_parses "macro <=>;end", Macro.new("<=>", body: Expressions.new)
      it_parses "macro &+;end", Macro.new("&+", body: Expressions.new)
      it_parses "macro &-;end", Macro.new("&-", body: Expressions.new)
      it_parses "macro &*;end", Macro.new("&*", body: Expressions.new)
      it_parses "macro &**;end", Macro.new("&**", body: Expressions.new)
    end

    assert_syntax_error "macro !;end", "'!' is a pseudo-method and can't be redefined"

    it_parses "def foo;{{@type}};end", Def.new("foo", body: Expressions.from([MacroExpression.new("@type".instance_var)] of ASTNode), macro_def: true)

    it_parses "macro foo;bar{% begin %}body{% end %}baz;end", Macro.new("foo", [] of Arg, Expressions.from(["bar".macro_literal, MacroIf.new(true.bool, "body".macro_literal), "baz;".macro_literal] of ASTNode))

    it_parses "macro x\n%{}\nend", Macro.new("x", body: MacroLiteral.new("%{}\n"))

    it_parses "def foo : Int32\n1\nend", Def.new("foo", body: 1.int32, return_type: "Int32".path)
    it_parses "def foo(x) : Int32\n1\nend", Def.new("foo", args: ["x".arg], body: 1.int32, return_type: "Int32".path)

    it_parses "abstract def foo : Int32", Def.new("foo", return_type: "Int32".path, abstract: true)
    it_parses "abstract def foo(x) : Int32", Def.new("foo", args: ["x".arg], return_type: "Int32".path, abstract: true)

    it_parses "{% for x in y %}body{% end %}", MacroFor.new(["x".var], "y".var, "body".macro_literal)
    it_parses "{% for _, x, _ in y %}body{% end %}", MacroFor.new(["_".var, "x".var, "_".var], "y".var, "body".macro_literal)
    it_parses "{% if x %}body{% end %}", MacroIf.new("x".var, "body".macro_literal)
    it_parses "{% begin %}{% if true %}if true{% end %}\n{% if true %}end{% end %}{% end %}", MacroIf.new(true.bool, [MacroIf.new(true.bool, "if true".macro_literal), "\n".macro_literal, MacroIf.new(true.bool, "end".macro_literal)] of ASTNode)
    it_parses "{{ foo }}", MacroExpression.new("foo".var)

    it_parses "macro foo;%var;end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var"), MacroLiteral.new(";")] of ASTNode))
    it_parses "macro foo;%var{1, x} = hello;end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var", [1.int32, "x".var] of ASTNode), MacroLiteral.new(" = hello;")] of ASTNode))
    it_parses "macro foo;%var{}end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var", [] of ASTNode)] of ASTNode))
    it_parses "macro foo;%var{{1}}end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var"), MacroExpression.new(1.int32)] of ASTNode))
    assert_syntax_error "macro foo;%var{{x}end", %q(expecting token '}', not 'end')

    # #4087
    describe "suffix `if`/`unless` in macros after macro var" do
      it_parses "macro foo;%var if true;end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var"), " if true;".macro_literal] of ASTNode))
      it_parses "macro foo;var if true;end", Macro.new("foo", [] of Arg, "var if true;".macro_literal)
      it_parses "macro foo;if %var;true;end;end", Macro.new("foo", [] of Arg, Expressions.from(["if ".macro_literal, MacroVar.new("var"), ";true;".macro_literal, "end;".macro_literal] of ASTNode))
      it_parses "macro foo;if var;true;end;end", Macro.new("foo", [] of Arg, Expressions.from(["if var;true;".macro_literal, "end;".macro_literal] of ASTNode))

      it_parses "macro foo;%var unless true;end", Macro.new("foo", [] of Arg, Expressions.from([MacroVar.new("var"), " unless true;".macro_literal] of ASTNode))
      it_parses "macro foo;var unless true;end", Macro.new("foo", [] of Arg, "var unless true;".macro_literal)
      it_parses "macro foo;unless %var;true;end;end", Macro.new("foo", [] of Arg, Expressions.from(["unless ".macro_literal, MacroVar.new("var"), ";true;".macro_literal, "end;".macro_literal] of ASTNode))
      it_parses "macro foo;unless var;true;end;end", Macro.new("foo", [] of Arg, Expressions.from(["unless var;true;".macro_literal, "end;".macro_literal] of ASTNode))
    end

    {'i', 'q', 'r', 'w', 'W', 'x', 'Q'}.each do |ch|
      it_parses "macro foo;%#{ch}[#{ch}];end", Macro.new("foo", [] of Arg, "%#{ch}[#{ch}];".macro_literal)
    end

    it_parses "a = 1; pointerof(a)", [Assign.new("a".var, 1.int32), PointerOf.new("a".var)]
    it_parses "pointerof(@a)", PointerOf.new("@a".instance_var)
    it_parses "a = 1; pointerof(a)", [Assign.new("a".var, 1.int32), PointerOf.new("a".var)]
    it_parses "pointerof(@a)", PointerOf.new("@a".instance_var)

    it_parses "sizeof(X)", SizeOf.new("X".path)
    it_parses "instance_sizeof(X)", InstanceSizeOf.new("X".path)
    it_parses "alignof(X)", AlignOf.new("X".path)
    it_parses "instance_alignof(X)", InstanceAlignOf.new("X".path)
    it_parses "offsetof(X, @a)", OffsetOf.new("X".path, "@a".instance_var)
    it_parses "offsetof(X, 1)", OffsetOf.new("X".path, 1.int32)
    assert_syntax_error "offsetof(X, 1.0)", "expecting an integer offset, not '1.0'"
    assert_syntax_error "offsetof(X, 'c')", "expecting an instance variable or a integer offset, not 'c'"

    it_parses "foo.is_a?(Const)", IsA.new("foo".call, "Const".path)
    it_parses "foo.is_a?(Foo | Bar)", IsA.new("foo".call, Iyi::Union.new(["Foo".path, "Bar".path] of ASTNode))
    it_parses "foo.is_a? Const", IsA.new("foo".call, "Const".path)
    it_parses "foo.responds_to?(:foo)", RespondsTo.new("foo".call, "foo")
    it_parses "foo.responds_to? :foo", RespondsTo.new("foo".call, "foo")
    it_parses "if foo.responds_to? :foo\nx = 1\nend", If.new(RespondsTo.new("foo".call, "foo"), Assign.new("x".var, 1.int32))

    it_parses "is_a?(Const)", IsA.new("self".var, "Const".path)
    it_parses "responds_to?(:foo)", RespondsTo.new("self".var, "foo")
    it_parses "nil?", IsA.new("self".var, Path.global("Nil"), nil_check: true)
    it_parses "nil?(  )", IsA.new("self".var, Path.global("Nil"), nil_check: true)

    it_parses "foo.nil?", IsA.new("foo".call, Path.global("Nil"), nil_check: true)
    it_parses "foo.nil?(  )", IsA.new("foo".call, Path.global("Nil"), nil_check: true)

    it_parses "foo &.nil?", Call.new("foo", block: Block.new([Var.new("__arg0")], IsA.new(Var.new("__arg0"), Path.global("Nil"), nil_check: true)))
    it_parses "foo &.baz.qux do\nend", Call.new("foo",
      block: Block.new(["__arg0".var],
        Call.new(Call.new("__arg0".var, "baz"), "qux", block: Block.new)
      )
    )

    it_parses "{{ foo.nil? }}", MacroExpression.new(Call.new(Var.new("foo"), "nil?"))
    it_parses "{{ foo &.nil? }}", MacroExpression.new(Call.new("foo", block: Block.new([Var.new("__arg0")], Call.new(Var.new("__arg0"), "nil?"))))
    it_parses "{{ foo.nil?(foo) }}", MacroExpression.new(Call.new(Var.new("foo"), "nil?", [Var.new("foo")] of ASTNode))
    it_parses "{{ nil?(foo) }}", MacroExpression.new(Call.new("nil?", [Var.new("foo")] of ASTNode))

    it_parses "foo.!", Not.new("foo".call)
    it_parses "foo.!.!", Not.new(Not.new("foo".call))
    it_parses "foo.!(  )", Not.new("foo".call)

    it_parses "foo &.!", Call.new("foo", block: Block.new([Var.new("__arg0")], Not.new(Var.new("__arg0"))))

    # multiline pseudo methods (#8318)
    it_parses "sizeof(\n  Int32\n)", SizeOf.new(Path.new("Int32"))
    it_parses "instance_sizeof(\n  Int32\n)", InstanceSizeOf.new(Path.new("Int32"))
    it_parses "alignof(\n  Int32\n)", AlignOf.new(Path.new("Int32"))
    it_parses "instance_alignof(\n  Int32\n)", InstanceAlignOf.new(Path.new("Int32"))
    it_parses "typeof(\n  1\n)", TypeOf.new([1.int32] of ASTNode)
    it_parses "offsetof(\n  Foo,\n  @foo\n)", OffsetOf.new(Path.new("Foo"), InstanceVar.new("@foo"))
    it_parses "pointerof(\n  foo\n)", PointerOf.new("foo".call)
    it_parses "1.as(\n  Int32\n)", Cast.new(1.int32, Path.new("Int32"))
    it_parses "1.as?(\n  Int32\n)", NilableCast.new(1.int32, Path.new("Int32"))
    it_parses "1.is_a?(\n  Int32\n)", IsA.new(1.int32, Path.new("Int32"))
    it_parses "1.responds_to?(\n  :foo\n)", RespondsTo.new(1.int32, "foo")
    it_parses "1.nil?(\n)", IsA.new(1.int32, Path.global("Nil"), nil_check: true)
    it_parses "1.!(\n)", Not.new(1.int32)

    it_parses "/foo/", regex("foo")
    it_parses "/foo/i", regex("foo", RegexOptions::IGNORE_CASE)
    it_parses "/foo/m", regex("foo", RegexOptions::MULTILINE)
    it_parses "/foo/x", regex("foo", RegexOptions::EXTENDED)
    it_parses "/foo/imximx", regex("foo", RegexOptions::IGNORE_CASE | RegexOptions::MULTILINE | RegexOptions::EXTENDED)
    it_parses "/fo\\so/", regex("fo\\so")
    it_parses "/fo\#{1}o/", RegexLiteral.new(StringInterpolation.new(["fo".string, 1.int32, "o".string] of ASTNode))
    it_parses "/(fo\#{\"bar\"}\#{1}o)/", RegexLiteral.new(StringInterpolation.new(["(fo".string, "bar".string, 1.int32, "o)".string] of ASTNode))
    it_parses "%r(foo(bar))", regex("foo(bar)")
    it_parses "/ /", regex(" ")
    it_parses "/=/", regex("=")
    it_parses "/ hi /", regex(" hi ")
    it_parses "self / number", Call.new("self".var, "/", "number".call)
    it_parses "a == / /", Call.new("a".call, "==", regex(" "))
    it_parses "/ /", regex(" ")
    it_parses "/ /; / /", [regex(" "), regex(" ")] of ASTNode
    it_parses "/ /\n/ /", [regex(" "), regex(" ")] of ASTNode
    it_parses "a = / /", Assign.new("a".var, regex(" "))
    it_parses "(/ /)", Expressions.new([regex(" ")] of ASTNode)
    it_parses "a = /=/", Assign.new("a".var, regex("="))
    it_parses "a; if / /; / /; elsif / /; / /; end", ["a".call, If.new(regex(" "), regex(" "), If.new(regex(" "), regex(" ")))]
    it_parses "a; if / /\n/ /\nelsif / /\n/ /\nend", ["a".call, If.new(regex(" "), regex(" "), If.new(regex(" "), regex(" ")))]
    it_parses "a; unless / /; / /; else; / /; end", ["a".call, Unless.new(regex(" "), regex(" "), regex(" "))]
    it_parses "a\nunless / /\n/ /\nelse\n/ /\nend", ["a".call, Unless.new(regex(" "), regex(" "), regex(" "))]
    it_parses "a\nwhile / /; / /; end", ["a".call, While.new(regex(" "), regex(" "))]
    it_parses "a\nwhile / /\n/ /\nend", ["a".call, While.new(regex(" "), regex(" "))]
    it_parses "[/ /, / /]", ArrayLiteral.new([regex(" "), regex(" ")] of ASTNode)
    it_parses "{/ / => / /, / / => / /}", HashLiteral.new([HashLiteral::Entry.new(regex(" "), regex(" ")), HashLiteral::Entry.new(regex(" "), regex(" "))])
    it_parses "{/ /, / /}", TupleLiteral.new([regex(" "), regex(" ")] of ASTNode)
    it_parses "begin; / /; end", Expressions.new([regex(" ")] of ASTNode)
    it_parses "begin\n/ /\nend", Expressions.new([regex(" ")] of ASTNode)
    it_parses "/\\//", regex("/")
    it_parses "/\\ /", regex(" ")
    it_parses "%r(/)", regex("/")
    it_parses "%r(\\/)", regex("/")
    it_parses "%r(\\ )", regex(" ")
    it_parses "a()/3", Call.new("a".call, "/", 3.int32)
    it_parses "a() /3", Call.new("a".call, "/", 3.int32)
    it_parses "a.b() /3", Call.new(Call.new("a".call, "b"), "/", 3.int32)
    it_parses "def foo(x = / /); end", Def.new("foo", [Arg.new("x", regex(" "))])
    it_parses "begin 1 end / 2", Call.new(Expressions.new([1.int32] of ASTNode), "/", 2.int32)

    it_parses "1 =~ 2", Call.new(1.int32, "=~", 2.int32)
    it_parses "1.=~(2)", Call.new(1.int32, "=~", 2.int32)
    it_parses "def =~; end", Def.new("=~", [] of Arg)

    describe "global regex match data" do
      it_parses "$~", Global.new("$~")
      it_parses "$~.foo", Call.new(Global.new("$~"), "foo")
      it_parses "$0", Call.new(Global.new("$~"), "[]", 0.int32)
      it_parses "$1", Call.new(Global.new("$~"), "[]", 1.int32)
      it_parses "$1?", Call.new(Global.new("$~"), "[]?", 1.int32)
      it_parses "foo $1", Call.new("foo", Call.new(Global.new("$~"), "[]", 1.int32))
      it_parses "$~ = 1", Assign.new("$~".var, 1.int32)

      assert_syntax_error "$0 = 1", "global match data cannot be assigned to"
      assert_syntax_error "$0, $1 = [1, 2]", "global match data cannot be assigned to"
      assert_syntax_error "$0, a = {1, 2}", "global match data cannot be assigned to"

      assert_syntax_error "$2147483648"
      assert_syntax_error "$99999999999999999999999?", "Index $99999999999999999999999 doesn't fit in an Int32"

      it_parses "$?", Global.new("$?")
      it_parses "$?.foo", Call.new(Global.new("$?"), "foo")
      it_parses "foo $?", Call.new("foo", Global.new("$?"))
      it_parses "$? = 1", Assign.new("$?".var, 1.int32)
    end

    it_parses "foo /a/", Call.new("foo", regex("a"))
    it_parses "foo(/a/)", Call.new("foo", regex("a"))
    it_parses "foo(//)", Call.new("foo", regex(""))
    it_parses "foo(regex: //)", Call.new("foo", [] of ASTNode, named_args: [NamedArgument.new("regex", regex(""))])

    it_parses "foo(/ /)", Call.new("foo", regex(" "))
    it_parses "foo(/ /, / /)", Call.new("foo", [regex(" "), regex(" ")] of ASTNode)
    it_parses "foo a, / /", Call.new("foo", ["a".call, regex(" ")] of ASTNode)
    it_parses "foo /;/", Call.new("foo", regex(";"))

    it_parses "foo out x; x", [Call.new("foo", Out.new("x".var)), "x".var]
    it_parses "foo(out x); x", [Call.new("foo", Out.new("x".var)), "x".var]
    it_parses "foo out @x; @x", [Call.new("foo", Out.new("@x".instance_var)), "@x".instance_var]
    it_parses "foo(out @x); @x", [Call.new("foo", Out.new("@x".instance_var)), "@x".instance_var]
    it_parses "foo out _", Call.new("foo", Out.new(Underscore.new))
    it_parses "foo z: out x; x", [Call.new("foo", named_args: [NamedArgument.new("z", Out.new("x".var))]), "x".var]

    it_parses "{1 => 2, 3 => 4}", HashLiteral.new([HashLiteral::Entry.new(1.int32, 2.int32), HashLiteral::Entry.new(3.int32, 4.int32)])
    it_parses "{1 =>\n2, 3 =>\n4}", HashLiteral.new([HashLiteral::Entry.new(1.int32, 2.int32), HashLiteral::Entry.new(3.int32, 4.int32)])
    it_parses %({A::B => 1, C::D => 2}), HashLiteral.new([HashLiteral::Entry.new(Path.new("A", "B"), 1.int32), HashLiteral::Entry.new(Path.new("C", "D"), 2.int32)])
    assert_syntax_error %({"foo" => 1, "bar": 2}), "can't use 'key: value' syntax in a hash literal"

    it_parses "{a: 1}", NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("a", 1.int32)])
    it_parses "{a: 1, b: 2}", NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("a", 1.int32), NamedTupleLiteral::Entry.new("b", 2.int32)])
    it_parses "{A: 1, B: 2}", NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("A", 1.int32), NamedTupleLiteral::Entry.new("B", 2.int32)])

    it_parses %({"foo": 1}), NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("foo", 1.int32)])
    it_parses %({"foo": 1, "bar": 2}), NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("foo", 1.int32), NamedTupleLiteral::Entry.new("bar", 2.int32)])

    assert_syntax_error "{\"\": 1}", "named tuple name cannot be empty"
    assert_syntax_error "{a: 1, \"\": 2}", "named tuple name cannot be empty"
    assert_syntax_error "{a: 1, a: 2}", "duplicated key: a"
    assert_syntax_error "{a[0]: 1}", "expecting token '=>', not ':'"
    assert_syntax_error "{a[]: 1}", "expecting token '=>', not ':'"

    it_parses "{} of Int => Double", HashLiteral.new([] of HashLiteral::Entry, of: HashLiteral::Entry.new("Int".path, "Double".path))
    it_parses "{} of Int32 -> Int32 => Int32", HashLiteral.new([] of HashLiteral::Entry, of: HashLiteral::Entry.new(ProcNotation.new(["Int32".path] of ASTNode, "Int32".path), "Int32".path))

    it_parses "require \"foo\"", Require.new("foo")
    it_parses "require \"foo\"; [1]", [Require.new("foo"), ([1.int32] of ASTNode).array]

    it_parses "case 1; when 1; 2; else; 3; end", Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], 3.int32, exhaustive: false)
    it_parses "case 1; when 0, 1; 2; else; 3; end", Case.new(1.int32, [When.new([0.int32, 1.int32] of ASTNode, 2.int32)], 3.int32, exhaustive: false)
    it_parses "case 1\nwhen 1\n2\nelse\n3\nend", Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], 3.int32, exhaustive: false)
    it_parses "case 1\nwhen 1\n2\nend", Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case / /; when / /; / /; else; / /; end", Case.new(regex(" "), [When.new([regex(" ")] of ASTNode, regex(" "))], regex(" "), exhaustive: false)
    it_parses "case / /\nwhen / /\n/ /\nelse\n/ /\nend", Case.new(regex(" "), [When.new([regex(" ")] of ASTNode, regex(" "))], regex(" "), exhaustive: false)

    it_parses "case 1; when 1 then 2; else; 3; end", Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], 3.int32, exhaustive: false)
    it_parses "case 1; when x then 2; else; 3; end", Case.new(1.int32, [When.new(["x".call] of ASTNode, 2.int32)], 3.int32, exhaustive: false)
    it_parses "case 1\nwhen 1\n2\nend\nif a\nend", [Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], else: nil, exhaustive: false), If.new("a".call)]
    it_parses "case\n1\nwhen 1\n2\nend\nif a\nend", [Case.new(1.int32, [When.new([1.int32] of ASTNode, 2.int32)], else: nil, exhaustive: false), If.new("a".call)]

    it_parses "case 1\nwhen .foo\n2\nend", Case.new(1.int32, [When.new([Call.new(ImplicitObj.new, "foo")] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case 1\nwhen .responds_to?(:foo)\n2\nend", Case.new(1.int32, [When.new([RespondsTo.new(ImplicitObj.new, "foo")] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case 1\nwhen .is_a?(T)\n2\nend", Case.new(1.int32, [When.new([IsA.new(ImplicitObj.new, "T".path)] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case 1\nwhen .as(T)\n2\nend", Case.new(1.int32, [When.new([Cast.new(ImplicitObj.new, "T".path)] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case 1\nwhen .as?(T)\n2\nend", Case.new(1.int32, [When.new([NilableCast.new(ImplicitObj.new, "T".path)] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case 1\nwhen .!()\n2\nend", Case.new(1.int32, [When.new([Not.new(ImplicitObj.new)] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case when 1\n2\nend", Case.new(nil, [When.new([1.int32] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case \nwhen 1\n2\nend", Case.new(nil, [When.new([1.int32] of ASTNode, 2.int32)], else: nil, exhaustive: false)
    it_parses "case {1, 2}\nwhen {3, 4}\n5\nend", Case.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode), [When.new([TupleLiteral.new([3.int32, 4.int32] of ASTNode)] of ASTNode, 5.int32)], else: nil, exhaustive: false)
    it_parses "case {1, 2}\nwhen {3, 4}, {5, 6}\n7\nend", Case.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode), [When.new([TupleLiteral.new([3.int32, 4.int32] of ASTNode), TupleLiteral.new([5.int32, 6.int32] of ASTNode)] of ASTNode, 7.int32)], else: nil, exhaustive: false)
    it_parses "case {1, 2}\nwhen {.foo, .bar}\n5\nend", Case.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode), [When.new([TupleLiteral.new([Call.new(ImplicitObj.new, "foo"), Call.new(ImplicitObj.new, "bar")] of ASTNode)] of ASTNode, 5.int32)], else: nil, exhaustive: false)
    it_parses "case {1, 2}\nwhen foo\n5\nend", Case.new(TupleLiteral.new([1.int32, 2.int32] of ASTNode), [When.new(["foo".call] of ASTNode, 5.int32)], else: nil, exhaustive: false)
    it_parses "case a\nwhen b\n1 / 2\nelse\n1 / 2\nend", Case.new("a".call, [When.new(["b".call] of ASTNode, Call.new(1.int32, "/", 2.int32))], Call.new(1.int32, "/", 2.int32), exhaustive: false)
    it_parses "case a\nwhen b\n/ /\n\nelse\n/ /\nend", Case.new("a".call, [When.new(["b".call] of ASTNode, RegexLiteral.new(StringLiteral.new(" ")))], RegexLiteral.new(StringLiteral.new(" ")), exhaustive: false)
    assert_syntax_error "case {1, 2}; when {3}; 4; end", "wrong number of tuple elements (given 1, expected 2)", 1, 19
    it_parses "case 1; end", Case.new(1.int32, [] of When, else: nil, exhaustive: false)
    it_parses "case foo; end", Case.new("foo".call, [] of When, else: nil, exhaustive: false)
    it_parses "case\nend", Case.new(nil, [] of When, else: nil, exhaustive: false)
    it_parses "case;end", Case.new(nil, [] of When, else: nil, exhaustive: false)
    it_parses "case 1\nelse\n2\nend", Case.new(1.int32, [] of When, 2.int32, exhaustive: false)
    it_parses "a = 1\ncase 1\nwhen a then 1\nend", [Assign.new("a".var, 1.int32), Case.new(1.int32, [When.new(["a".var] of ASTNode, 1.int32)], else: nil, exhaustive: false)] of ASTNode
    it_parses "case\nwhen true\n1\nend", Case.new(nil, [When.new([true.bool] of ASTNode, 1.int32)] of When, else: nil, exhaustive: false)
    it_parses "case;when true;1;end", Case.new(nil, [When.new([true.bool] of ASTNode, 1.int32)] of When, else: nil, exhaustive: false)

    it_parses "case 1\nin Int32; 2; end", Case.new(1.int32, [When.new(["Int32".path] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin Int32.class; 2; end", Case.new(1.int32, [When.new([Call.new("Int32".path, "class")] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin Foo(Int32); 2; end", Case.new(1.int32, [When.new([Generic.new("Foo".path, ["Int32".path] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin false; 2; end", Case.new(1.int32, [When.new([false.bool] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin true; 2; end", Case.new(1.int32, [When.new([true.bool] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin nil; 2; end", Case.new(1.int32, [When.new([NilLiteral.new] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case 1\nin .bar?; 2; end", Case.new(1.int32, [When.new([Call.new(ImplicitObj.new, "bar?")] of ASTNode, 2.int32)], else: nil, exhaustive: true)

    it_parses "case {1}\nin {Int32}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new(["Int32".path] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {Int32.class}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([Call.new("Int32".path, "class")] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {Foo(Int32)}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([Generic.new("Foo".path, ["Int32".path] of ASTNode)] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {false}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([false.bool] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {true}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([true.bool] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {nil}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([NilLiteral.new] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {.bar?}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([Call.new(ImplicitObj.new, "bar?")] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)
    it_parses "case {1}\nin {_}; 2; end", Case.new(TupleLiteral.new([1.int32] of ASTNode), [When.new([TupleLiteral.new([Underscore.new] of ASTNode)] of ASTNode, 2.int32)], else: nil, exhaustive: true)

    assert_syntax_error "case 1\nin Int32; 2; when 2", "expected 'in', not 'when'"
    assert_syntax_error "case 1\nwhen Int32; 2; in 2", "expected 'when', not 'in'"
    assert_syntax_error "case 1\nin Int32; 2; else", "exhaustive case (case ... in) doesn't allow an 'else'"
    assert_syntax_error "case 1\nin 1; 2", "expression of exhaustive case (case ... in) must be a constant (like `IO::Memory`), a generic (like `Array(Int32)`), a bool literal (true or false), a nil literal (nil) or a question method (like `.red?`)"
    assert_syntax_error "case 1\nin .nil?; 2", "expression of exhaustive case (case ... in) must be a constant (like `IO::Memory`), a generic (like `Array(Int32)`), a bool literal (true or false), a nil literal (nil) or a question method (like `.red?`)"
    assert_syntax_error "case 1\nin _;", "'when _' is not supported"

    atomic_methods = Iyi::Parser::AtomicWithMethodCheck.join(", ")
    assert_syntax_error "case 1\nwhen .=(2)", "expecting any of these tokens: #{atomic_methods} (not '=')"
    assert_syntax_error "case 1\nwhen .+=(2)", "expecting any of these tokens: #{atomic_methods} (not '+=')"
    assert_syntax_error "case 1\nwhen .&&(2)", "expecting any of these tokens: #{atomic_methods} (not '&&')"

    it_parses "case 1; when 2 then /foo/; end", Case.new(1.int32, [When.new([2.int32] of ASTNode, RegexLiteral.new("foo".string))], else: nil, exhaustive: false)

    it_parses "select\nwhen foo\n2\nend", Select.new([When.new("foo".call, 2.int32)])
    it_parses "select\nwhen foo\n2\nwhen bar\n4\nend", Select.new([When.new("foo".call, 2.int32), When.new("bar".call, 4.int32)])
    it_parses "select\nwhen foo\n2\nelse\n3\nend", Select.new([When.new("foo".call, 2.int32)], 3.int32)

    assert_syntax_error "select\nwhen 1\n2\nend", "invalid select when expression: must be an assignment or call"

    it_parses "def foo(x); end; x", [Def.new("foo", ["x".arg]), "x".call]
    it_parses "def foo; / /; end", Def.new("foo", body: regex(" "))

    it_parses "\"foo\#{bar}baz\"", StringInterpolation.new(["foo".string, "bar".call, "baz".string] of ASTNode)
    it_parses "qux \"foo\#{bar do end}baz\"", Call.new("qux", StringInterpolation.new(["foo".string, Call.new("bar", block: Block.new), "baz".string] of ASTNode))
    it_parses "\"\#{1\n}\"", StringInterpolation.new([1.int32] of ASTNode)

    # When interpolating a string we don't necessarily need interpolation.
    # This is useful for example when interpolating __FILE__ and __DIR__
    it_parses "\"foo\#{\"bar\"}baz\"", "foobarbaz".string

    it_parses "lib LibFoo\nend\nif true\nend", [LibDef.new("LibFoo".path), If.new(true.bool)]

    it_parses "foo(\n1\n)", Call.new("foo", 1.int32)

    it_parses "a = 1\nfoo - a", [Assign.new("a".var, 1.int32), Call.new("foo".call, "-", "a".var)]
    it_parses "a = 1\nfoo -a", [Assign.new("a".var, 1.int32), Call.new("foo", Call.new("a".var, "-"))]

    it_parses "a : Foo", TypeDeclaration.new("a".var, "Foo".path)
    it_parses "a : Foo | Int32", TypeDeclaration.new("a".var, Iyi::Union.new(["Foo".path, "Int32".path] of ASTNode))
    it_parses "@a : Foo", TypeDeclaration.new("@a".instance_var, "Foo".path)
    it_parses "@a : Foo | Int32", TypeDeclaration.new("@a".instance_var, Iyi::Union.new(["Foo".path, "Int32".path] of ASTNode))
    it_parses "@@a : Foo", TypeDeclaration.new("@@a".class_var, "Foo".path)

    it_parses "a : Foo = 1", TypeDeclaration.new("a".var, "Foo".path, 1.int32)
    it_parses "@a : Foo = 1", TypeDeclaration.new("@a".instance_var, "Foo".path, 1.int32)
    it_parses "@@a : Foo = 1", TypeDeclaration.new("@@a".class_var, "Foo".path, 1.int32)

    it_parses "FOO : Int64 = 1", TypeDeclaration.new("FOO".path, "Int64".path, 1.int32)
    it_parses "FOO : Foo::Bar = 1", TypeDeclaration.new("FOO".path, Path.new(["Foo", "Bar"]), 1.int32)
    it_parses "Foo::BAR : Int64 = 1", TypeDeclaration.new(Path.new(["Foo", "BAR"]), "Int64".path, 1.int32)
    it_parses "::FOO : Int64 = 1", TypeDeclaration.new("FOO".path(global: true), "Int64".path, 1.int32)
    it_parses "::Foo::BAR : Int64 = 1", TypeDeclaration.new(Path.new(["Foo", "BAR"], global: true), "Int64".path, 1.int32)
    assert_syntax_warning "FOO: Int64 = 1", "space required before colon in type declaration (run `iyi fmt` to fix this)"
    assert_syntax_warning "::FOO: Int64 = 1", "space required before colon in type declaration (run `iyi fmt` to fix this)"
    assert_syntax_error "FOO : Int64", "expected '=' for constant type declaration"
    assert_syntax_error "::FOO : Int64", "expected '=' for constant type declaration"

    it "computes name_size for a TypeDeclaration whose var is a Path (#13443)" do
      Parser.parse("FOO : Int64 = 1").as(TypeDeclaration).name_size.should eq("FOO".size)
      Parser.parse("Foo::BAR : Int64 = 1").as(TypeDeclaration).name_size.should eq("Foo::BAR".size)
      Parser.parse("::FOO : Int64 = 1").as(TypeDeclaration).name_size.should eq("::FOO".size)
    end

    it_parses "Foo?", Generic.new("Union".path(global: true), ["Foo".path, "Nil".path(global: true)] of ASTNode)
    it_parses "a : Foo*", TypeDeclaration.new("a".var, Generic.new("Pointer".path(global: true), ["Foo".path] of ASTNode, suffix: Generic::Suffix::Asterisk))
    it_parses "a : Foo[12]", TypeDeclaration.new("a".var, Generic.new("StaticArray".path(global: true), ["Foo".path, 12.int32] of ASTNode, suffix: Generic::Suffix::Bracket))

    it_parses "Foo()?", Generic.new("Union".path(global: true), [Generic.new("Foo".path, [] of ASTNode), "Nil".path(global: true)] of ASTNode)
    it_parses "a : Foo()*", TypeDeclaration.new("a".var, Generic.new("Pointer".path(global: true), [Generic.new("Foo".path, [] of ASTNode)] of ASTNode, suffix: Generic::Suffix::Asterisk))
    it_parses "a : Foo()[12]", TypeDeclaration.new("a".var, Generic.new("StaticArray".path(global: true), [Generic.new("Foo".path, [] of ASTNode), 12.int32] of ASTNode, suffix: Generic::Suffix::Bracket))

    it_parses "a = uninitialized Foo; a", [UninitializedVar.new("a".var, "Foo".path), "a".var]
    it_parses "@a = uninitialized Foo", UninitializedVar.new("@a".instance_var, "Foo".path)
    it_parses "@@a = uninitialized Foo", UninitializedVar.new("@@a".class_var, "Foo".path)

    it_parses "()", Expressions.new([Nop.new] of ASTNode)
    it_parses "(1; 2; 3)", [1.int32, 2.int32, 3.int32] of ASTNode

    it_parses "begin; rescue; end", ExceptionHandler.new(Nop.new, [Rescue.new])
    it_parses "begin; 1; rescue; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32)])
    it_parses "begin; 1; ensure; 2; end", ExceptionHandler.new(1.int32, ensure: 2.int32)
    it_parses "begin\n1\nensure\n2\nend", ExceptionHandler.new(1.int32, ensure: 2.int32)
    it_parses "begin; 1; rescue Foo; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, ["Foo".path] of ASTNode)])
    it_parses "begin; 1; rescue ::Foo; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, [Path.global("Foo")] of ASTNode)])
    it_parses "begin; 1; rescue Foo | Bar; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, ["Foo".path, "Bar".path] of ASTNode)])
    it_parses "begin; 1; rescue ::Foo | ::Bar; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, [Path.global("Foo"), Path.global("Bar")] of ASTNode)])
    it_parses "begin; 1; rescue ex : Foo | Bar; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, ["Foo".path, "Bar".path] of ASTNode, "ex")])
    it_parses "begin; 1; rescue ex : ::Foo | ::Bar; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, [Path.global("Foo"), Path.global("Bar")] of ASTNode, "ex")])
    it_parses "begin; 1; rescue ex; 2; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32, nil, "ex")])
    it_parses "begin; 1; rescue; 2; else; 3; end", ExceptionHandler.new(1.int32, [Rescue.new(2.int32)], 3.int32)
    it_parses "begin; 1; rescue ex; 2; end; ex", [ExceptionHandler.new(1.int32, [Rescue.new(2.int32, nil, "ex")]), "ex".var]
    it_parses "begin; begin; ensure; end; end", [Expressions.new([ExceptionHandler.new(Nop.new, ensure: Nop.new)] of ASTNode)]
    it_parses "begin; begin; ensure; end; rescue; end", [ExceptionHandler.new(ExceptionHandler.new(Nop.new, ensure: Nop.new), rescues: [Rescue.new])]

    it_parses "def foo(); 1; rescue; 2; end", Def.new("foo", body: ExceptionHandler.new(1.int32, [Rescue.new(2.int32)]))

    it_parses "1.tap do; 1; rescue; 2; end", Call.new(1.int32, "tap", block: Block.new(body: ExceptionHandler.new(1.int32, [Rescue.new(2.int32)])))
    it_parses "-> do; 1; rescue; 2; end", ProcLiteral.new(Def.new("->", body: ExceptionHandler.new(1.int32, [Rescue.new(2.int32)])))
    it_parses "1.tap do |x|; 1; rescue; x; end", Call.new(1.int32, "tap", block: Block.new(["x".var], body: ExceptionHandler.new(1.int32, [Rescue.new("x".var)])))

    it_parses "1 rescue 2", ExceptionHandler.new(1.int32, [Rescue.new(2.int32)])
    it_parses "x = 1 rescue 2", Assign.new("x".var, ExceptionHandler.new(1.int32, [Rescue.new(2.int32)]))
    it_parses "x = 1 ensure 2", Assign.new("x".var, ExceptionHandler.new(1.int32, ensure: 2.int32))
    it_parses "a = 1; a rescue a", [Assign.new("a".var, 1.int32), ExceptionHandler.new("a".var, [Rescue.new("a".var)])]
    it_parses "a = 1; yield a rescue a", [Assign.new("a".var, 1.int32), ExceptionHandler.new(Yield.new(["a".var] of ASTNode), [Rescue.new("a".var)])]

    it_parses "1 ensure 2", ExceptionHandler.new(1.int32, ensure: 2.int32)
    it_parses "1 rescue 2", ExceptionHandler.new(1.int32, [Rescue.new(2.int32)])

    it_parses "foo ensure 2", ExceptionHandler.new("foo".call, ensure: 2.int32)
    it_parses "foo rescue 2", ExceptionHandler.new("foo".call, [Rescue.new(2.int32)])

    it_parses "a = 1; a ensure a", [Assign.new("a".var, 1.int32), ExceptionHandler.new("a".var, ensure: "a".var)]
    it_parses "a = 1; yield a ensure a", [Assign.new("a".var, 1.int32), ExceptionHandler.new(Yield.new(["a".var] of ASTNode), ensure: "a".var)]

    it_parses "1 <= 2 <= 3", Call.new(Call.new(1.int32, "<=", 2.int32), "<=", 3.int32)
    it_parses "1 == 2 == 3 == 4", Call.new(Call.new(Call.new(1.int32, "==", 2.int32), "==", 3.int32), "==", 4.int32)

    it_parses "-> do end", ProcLiteral.new
    it_parses "-> { }", ProcLiteral.new
    it_parses "->() { }", ProcLiteral.new
    it_parses "->(x : Int32) { }", ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Int32".path)]))
    it_parses "->(x : Int32) { x }", ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Int32".path)], "x".var))
    it_parses "->(x) { x }", ProcLiteral.new(Def.new("->", [Arg.new("x")], "x".var))
    it_parses "x = 1; ->{ x }", [Assign.new("x".var, 1.int32), ProcLiteral.new(Def.new("->", body: "x".var))]
    it_parses "f ->{ a do\n end\n }", Call.new("f", ProcLiteral.new(Def.new("->", body: Call.new("a", block: Block.new))))

    it_parses "-> : Int32 { }", ProcLiteral.new(Def.new("->", return_type: "Int32".path))
    it_parses "->\n:\nInt32\n{\n}", ProcLiteral.new(Def.new("->", return_type: "Int32".path))
    it_parses "->() : Int32 { }", ProcLiteral.new(Def.new("->", return_type: "Int32".path))
    it_parses "->() : Int32 do end", ProcLiteral.new(Def.new("->", return_type: "Int32".path))
    it_parses "->(x : Int32) : Int32 { }", ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Int32".path)], return_type: "Int32".path))

    assert_syntax_error "-> :Int32 { }", "a space is mandatory between ':' and return type"
    assert_syntax_error "->() :Int32 { }", "a space is mandatory between ':' and return type"

    %w(foo foo= foo? foo!).each do |method|
      it_parses "->#{method}", ProcPointer.new(nil, method)
      it_parses "foo = 1; ->foo.#{method}", [Assign.new("foo".var, 1.int32), ProcPointer.new("foo".var, method)]
      it_parses "->Foo.#{method}", ProcPointer.new("Foo".path, method)
      it_parses "->@foo.#{method}", ProcPointer.new("@foo".instance_var, method)
      it_parses "->@@foo.#{method}", ProcPointer.new("@@foo".class_var, method)
      it_parses "->::#{method}", ProcPointer.new(nil, method, global: true)
      it_parses "->::Foo.#{method}", ProcPointer.new(Path.global("Foo"), method)
    end

    assert_syntax_error "->::foo.foo", "ProcPointer of local variable cannot be global"
    assert_syntax_error "->::@foo.foo", "ProcPointer of instance variable cannot be global"
    assert_syntax_error "->::@@foo.foo", "ProcPointer of class variable cannot be global"

    it_parses "->Foo::Bar::Baz.foo", ProcPointer.new(["Foo", "Bar", "Baz"].path, "foo")
    it_parses "->foo(Int32, Float64)", ProcPointer.new(nil, "foo", ["Int32".path, "Float64".path] of ASTNode)
    it_parses "foo = 1; ->foo.bar(Int32)", [Assign.new("foo".var, 1.int32), ProcPointer.new("foo".var, "bar", ["Int32".path] of ASTNode)]
    it_parses "->foo(Void*)", ProcPointer.new(nil, "foo", ["Void".path.pointer_of] of ASTNode)
    it_parses "call ->foo", Call.new("call", ProcPointer.new(nil, "foo"))
    it_parses "[] of ->\n", ArrayLiteral.new(of: ProcNotation.new)

    it_parses "foo &->bar", Call.new("foo", block_arg: ProcPointer.new(nil, "bar"))

    it_parses "foo.bar = {} of Int32 => Int32", Call.new("foo".call, "bar=", HashLiteral.new(of: HashLiteral::Entry.new("Int32".path, "Int32".path)))

    it_parses "alias Foo = Bar", Alias.new("Foo".path, "Bar".path)
    it_parses "alias Foo::Bar = Baz", Alias.new(Path.new("Foo", "Bar"), "Baz".path)
    assert_syntax_error "alias Foo?"

    it_parses "def foo\n1\nend\nif 1\nend", [Def.new("foo", body: 1.int32), If.new(1.int32)] of ASTNode

    assert_syntax_error "1 as Bar"
    assert_syntax_error "1 as? Bar"

    it_parses "1.as Bar", Cast.new(1.int32, "Bar".path)
    it_parses "1.as(Bar)", Cast.new(1.int32, "Bar".path)
    it_parses "foo.as(Bar)", Cast.new("foo".call, "Bar".path)
    it_parses "foo.bar.as(Bar)", Cast.new(Call.new("foo".call, "bar"), "Bar".path)
    it_parses "call(foo.as Bar, Baz)", Call.new("call", args: [Cast.new("foo".call, "Bar".path), "Baz".path] of ASTNode)

    it_parses "as(Bar)", Cast.new(Var.new("self"), "Bar".path)

    it_parses "1.as? Bar", NilableCast.new(1.int32, "Bar".path)
    it_parses "1.as?(Bar)", NilableCast.new(1.int32, "Bar".path)
    it_parses "as?(Bar)", NilableCast.new(Var.new("self"), "Bar".path)

    it_parses "typeof(1)", TypeOf.new([1.int32] of ASTNode)

    # #10521
    it_parses "typeof(a = 1); a", [TypeOf.new([Assign.new("a".var, 1.int32)] of ASTNode), "a".call]

    it_parses "puts ~1", Call.new("puts", Call.new(1.int32, "~"))

    it_parses "foo\n.bar", Call.new("foo".call, "bar")
    it_parses "foo\n   .bar", Call.new("foo".call, "bar")
    it_parses "foo\n\n  .bar", Call.new("foo".call, "bar")
    it_parses "foo\n  #comment\n  .bar", Call.new("foo".call, "bar")

    it_parses "{1}", TupleLiteral.new([1.int32] of ASTNode)
    it_parses "{1, 2, 3}", TupleLiteral.new([1.int32, 2.int32, 3.int32] of ASTNode)
    it_parses "{A::B}", TupleLiteral.new([Path.new("A", "B")] of ASTNode)
    it_parses "{\n1,\n2\n}", TupleLiteral.new([1.int32, 2.int32] of ASTNode)
    it_parses "{\n1\n}", TupleLiteral.new([1.int32] of ASTNode)
    it_parses "{\n{1}\n}", TupleLiteral.new([TupleLiteral.new([1.int32] of ASTNode)] of ASTNode)
    it_parses %({"".id}), TupleLiteral.new([Call.new("".string, "id")] of ASTNode)

    it_parses "foo { a = 1 }; a", [Call.new("foo", block: Block.new(body: Assign.new("a".var, 1.int32))), "a".call] of ASTNode

    it_parses "foo.bar(1).baz", Call.new(Call.new("foo".call, "bar", 1.int32), "baz")

    it_parses "b.c ||= 1", OpAssign.new(Call.new("b".call, "c"), "||", 1.int32)
    it_parses "b.c &&= 1", OpAssign.new(Call.new("b".call, "c"), "&&", 1.int32)

    it_parses "a = 1; class Foo; @x = a; end", [Assign.new("a".var, 1.int32), ClassDef.new("Foo".path, Assign.new("@x".instance_var, "a".call))]

    it_parses "@[Foo]", Annotation.new("Foo".path)
    it_parses "@[Foo()]", Annotation.new("Foo".path)
    it_parses "@[Foo(1)]", Annotation.new("Foo".path, [1.int32] of ASTNode)
    it_parses "@[Foo(\"hello\")]", Annotation.new("Foo".path, ["hello".string] of ASTNode)
    it_parses "@[Foo(1, foo: 2)]", Annotation.new("Foo".path, [1.int32] of ASTNode, [NamedArgument.new("foo", 2.int32)])
    it_parses "@[Foo(1, foo: 2\n)]", Annotation.new("Foo".path, [1.int32] of ASTNode, [NamedArgument.new("foo", 2.int32)])
    it_parses "@[Foo(\n1, foo: 2\n)]", Annotation.new("Foo".path, [1.int32] of ASTNode, [NamedArgument.new("foo", 2.int32)])
    it_parses "@[Foo::Bar]", Annotation.new(Path.new("Foo", "Bar"))

    assert_syntax_error "@[Foo(\"\": 1)]"

    it_parses "lib LibC\n@[Bar]; end", LibDef.new("LibC".path, Annotation.new("Bar".path))

    it_parses "Foo(_)", Generic.new("Foo".path, [Underscore.new] of ASTNode)

    it_parses "{% if true %}\n{% end %}\n{% if true %}\n{% end %}", [MacroIf.new(true.bool, MacroLiteral.new("\n")), MacroIf.new(true.bool, MacroLiteral.new("\n"))] of ASTNode
    it_parses "fun foo : Int32; 1; end; 2", [FunDef.new("foo", return_type: "Int32".path, body: 1.int32), 2.int32]

    it_parses "[] of ->;", ArrayLiteral.new([] of ASTNode, ProcNotation.new)
    it_parses "[] of ->\n1", [ArrayLiteral.new([] of ASTNode, ProcNotation.new), 1.int32]

    it_parses "def foo(x, *y); 1; end", Def.new("foo", [Arg.new("x"), Arg.new("y")], 1.int32, splat_index: 1)
    it_parses "macro foo(x, *y);end", Macro.new("foo", [Arg.new("x"), Arg.new("y")], body: Expressions.new, splat_index: 1)

    it_parses "def foo(x = 1, *y); 1; end", Def.new("foo", [Arg.new("x", 1.int32), Arg.new("y")], 1.int32, splat_index: 1)
    it_parses "def foo(x, *y : Int32); 1; end", Def.new("foo", [Arg.new("x"), Arg.new("y", restriction: "Int32".path)], 1.int32, splat_index: 1)
    it_parses "def foo(*y : *T); 1; end", Def.new("foo", [Arg.new("y", restriction: "T".path.splat)], 1.int32, splat_index: 0)

    it_parses "foo *bar", Call.new("foo", "bar".call.splat)
    it_parses "foo(*bar)", Call.new("foo", "bar".call.splat)
    it_parses "foo x, *bar", Call.new("foo", "x".call, "bar".call.splat)
    it_parses "foo(x, *bar, *baz, y)", Call.new("foo", ["x".call, "bar".call.splat, "baz".call.splat, "y".call] of ASTNode)
    it_parses "foo.bar=(*baz)", Call.new("foo".call, "bar=", "baz".call.splat)
    it_parses "foo.bar= *baz", Call.new("foo".call, "bar=", "baz".call.splat)
    it_parses "foo.bar = (1).abs", Call.new("foo".call, "bar=", Call.new(Expressions.new([1.int32] of ASTNode), "abs"))
    it_parses "foo[*baz]", Call.new("foo".call, "[]", "baz".call.splat)
    it_parses "foo[*baz] = 1", Call.new("foo".call, "[]=", ["baz".call.splat, 1.int32] of ASTNode)

    it_parses "foo **bar", Call.new("foo", DoubleSplat.new("bar".call))
    it_parses "foo(**bar)", Call.new("foo", DoubleSplat.new("bar".call))

    it_parses "foo 1, **bar", Call.new("foo", [1.int32, DoubleSplat.new("bar".call)] of ASTNode)
    it_parses "foo(1, **bar)", Call.new("foo", [1.int32, DoubleSplat.new("bar".call)] of ASTNode)

    it_parses "foo 1, **bar, &block", Call.new("foo", args: [1.int32, DoubleSplat.new("bar".call)] of ASTNode, block_arg: "block".call)
    it_parses "foo(1, **bar, &block)", Call.new("foo", args: [1.int32, DoubleSplat.new("bar".call)] of ASTNode, block_arg: "block".call)

    assert_syntax_error "foo **bar, 1", "argument not allowed after double splat"
    assert_syntax_error "foo(**bar, 1)", "argument not allowed after double splat"

    assert_syntax_error "foo **bar, *x", "splat not allowed after double splat"
    assert_syntax_error "foo(**bar, *x)", "splat not allowed after double splat"

    assert_syntax_error "foo **bar, out x", "out argument not allowed after double splat"
    assert_syntax_error "foo(**bar, out x)", "out argument not allowed after double splat"

    it_parses "private def foo; end", VisibilityModifier.new(Visibility::Private, Def.new("foo"))
    it_parses "protected def foo; end", VisibilityModifier.new(Visibility::Protected, Def.new("foo"))

    it_parses "`foo`", Call.new("`", "foo".string)
    it_parses "`foo\#{1}bar`", Call.new("`", StringInterpolation.new(["foo".string, 1.int32, "bar".string] of ASTNode))
    it_parses "`foo\\``", Call.new("`", "foo`".string)
    it_parses "%x(`which(foo)`)", Call.new("`", "`which(foo)`".string)

    it_parses "def `(cmd); 1; end", Def.new("`", ["cmd".arg], 1.int32)

    it_parses "def foo(bar = 1\n); 2; end", Def.new("foo", [Arg.new("bar", default_value: 1.int32)], 2.int32)

    it_parses "Set {1, 2, 3}", ArrayLiteral.new([1.int32, 2.int32, 3.int32] of ASTNode, name: "Set".path)
    it_parses "Set() {1, 2, 3}", ArrayLiteral.new([1.int32, 2.int32, 3.int32] of ASTNode, name: Generic.new("Set".path, [] of ASTNode))
    it_parses "Set(Int32) {1, 2, 3}", ArrayLiteral.new([1.int32, 2.int32, 3.int32] of ASTNode, name: Generic.new("Set".path, ["Int32".path] of ASTNode))

    describe "single splats inside container literals" do
      it_parses "{*1}", TupleLiteral.new([1.int32.splat] of ASTNode)
      it_parses "{*1, 2}", TupleLiteral.new([1.int32.splat, 2.int32] of ASTNode)
      it_parses "{1, *2}", TupleLiteral.new([1.int32, 2.int32.splat] of ASTNode)
      it_parses "{*1, *2}", TupleLiteral.new([1.int32.splat, 2.int32.splat] of ASTNode)
      it_parses "{1, *2, 3, *4, 5}", TupleLiteral.new([1.int32, 2.int32.splat, 3.int32, 4.int32.splat, 5.int32] of ASTNode)

      it_parses "[*1]", ArrayLiteral.new([1.int32.splat] of ASTNode)
      it_parses "[*1, 2]", ArrayLiteral.new([1.int32.splat, 2.int32] of ASTNode)
      it_parses "[1, *2]", ArrayLiteral.new([1.int32, 2.int32.splat] of ASTNode)
      it_parses "[*1, *2]", ArrayLiteral.new([1.int32.splat, 2.int32.splat] of ASTNode)
      it_parses "[1, *2, 3, *4, 5]", ArrayLiteral.new([1.int32, 2.int32.splat, 3.int32, 4.int32.splat, 5.int32] of ASTNode)

      it_parses "Set {*1, 2, *3}", ArrayLiteral.new([1.int32.splat, 2.int32, 3.int32.splat] of ASTNode, name: "Set".path)

      it_parses "[*[*[1]], *[2]]", ArrayLiteral.new([ArrayLiteral.new([ArrayLiteral.new([1.int32] of ASTNode).splat] of ASTNode).splat, ArrayLiteral.new([2.int32] of ASTNode).splat] of ASTNode)

      assert_syntax_error "{*1 => 2}"
      assert_syntax_error "{*a: 1}"
      assert_syntax_error "{1 => 2, *3}"
      assert_syntax_error "{a: 1, *2}"

      assert_syntax_error "case {*1}\nwhen {2}; 3; end", "splat is not allowed inside case expression"
      assert_syntax_error "case {1}\nwhen {*2}; 3; end"
      it_parses "case 1\nwhen {*2}; 3; end", Case.new(1.int32, [When.new([TupleLiteral.new([2.int32.splat] of ASTNode)] of ASTNode, 3.int32)], else: nil, exhaustive: false)

      it_parses "x = {*1}", Assign.new("x".var, TupleLiteral.new([1.int32.splat] of ASTNode))

      it_parses "{*1 * 2}", TupleLiteral.new([Call.new(1.int32, "*", 2.int32).splat] of ASTNode)
      it_parses "[*1 ** 2]", ArrayLiteral.new([Call.new(1.int32, "**", 2.int32).splat] of ASTNode)
      it_parses "Set {*{1} * 2}", ArrayLiteral.new([Call.new(TupleLiteral.new([1.int32] of ASTNode), "*", 2.int32).splat] of ASTNode, name: "Set".path)
    end

    it_parses "foo(Bar) { 1 }", Call.new("foo", args: ["Bar".path] of ASTNode, block: Block.new(body: 1.int32))
    it_parses "foo Bar { 1 }", Call.new("foo", args: [ArrayLiteral.new([1.int32] of ASTNode, name: "Bar".path)] of ASTNode)
    it_parses "foo(Bar { 1 })", Call.new("foo", args: [ArrayLiteral.new([1.int32] of ASTNode, name: "Bar".path)] of ASTNode)

    it_parses "\n\n__LINE__", 3.int32
    it_parses "__FILE__", "/foo/bar/baz.cr".string
    it_parses "__DIR__", "/foo/bar".string

    it_parses "def foo(x = __LINE__); end", Def.new("foo", args: [Arg.new("x", default_value: MagicConstant.new(:MAGIC_LINE))])
    it_parses "def foo(x = __FILE__); end", Def.new("foo", args: [Arg.new("x", default_value: MagicConstant.new(:MAGIC_FILE))])
    it_parses "def foo(x = __DIR__); end", Def.new("foo", args: [Arg.new("x", default_value: MagicConstant.new(:MAGIC_DIR))])

    it_parses "macro foo(x = __LINE__);end", Macro.new("foo", body: Expressions.new, args: [Arg.new("x", default_value: MagicConstant.new(:MAGIC_LINE))])

    it_parses "1 \\\n + 2", Call.new(1.int32, "+", 2.int32)
    it_parses "1\\\n + 2", Call.new(1.int32, "+", 2.int32)
    it_parses "1 \\\r\n + 2", Call.new(1.int32, "+", 2.int32)
    it_parses "1\\\r\n + 2", Call.new(1.int32, "+", 2.int32)

    it_parses %("hello " \\\n "world"), StringLiteral.new("hello world")
    it_parses %("hello "\\\n"world"), StringLiteral.new("hello world")
    it_parses %("hello " \\\r\n "world"), StringLiteral.new("hello world")
    it_parses %("hello "\\\r\n"world"), StringLiteral.new("hello world")
    it_parses %("hello \#{1}" \\\n "\#{2} world"), StringInterpolation.new(["hello ".string, 1.int32, 2.int32, " world".string] of ASTNode)
    it_parses %("hello \#{1}" \\\r\n "\#{2} world"), StringInterpolation.new(["hello ".string, 1.int32, 2.int32, " world".string] of ASTNode)
    it_parses "<<-HERE\nHello, mom! I am HERE.\nHER dress is beautiful.\nHE is OK.\n  HERESY\nHERE",
      "Hello, mom! I am HERE.\nHER dress is beautiful.\nHE is OK.\n  HERESY".string_interpolation
    it_parses "<<-HERE\n   One\n  Zero\n  HERE", " One\nZero".string_interpolation
    it_parses "<<-HERE\n   One \\n Two\n  Zero\n  HERE", " One \n Two\nZero".string_interpolation
    it_parses "<<-HERE\n   One\n\n  Zero\n  HERE", " One\n\nZero".string_interpolation
    it_parses "<<-HERE\n   One\n \n  Zero\n  HERE", " One\n\nZero".string_interpolation
    it_parses "<<-HERE\n   \#{1}One\n  \#{2}Zero\n  HERE", StringInterpolation.new([" ".string, 1.int32, "One\n".string, 2.int32, "Zero".string] of ASTNode)
    it_parses "<<-HERE\n  foo\#{1}bar\n   baz\n  HERE", StringInterpolation.new(["foo".string, 1.int32, "bar\n baz".string] of ASTNode)
    it_parses "<<-HERE\r\n   One\r\n  Zero\r\n  HERE", " One\r\nZero".string_interpolation
    it_parses "<<-HERE\r\n   One\r\n  Zero\r\n  HERE\r\n", " One\r\nZero".string_interpolation
    it_parses "<<-SOME\n  Sa\n  Se\n  SOME", "Sa\nSe".string_interpolation
    it_parses "<<-HERE\n  \#{1} \#{2}\n  HERE", StringInterpolation.new([1.int32, " ".string, 2.int32] of ASTNode)
    it_parses "<<-HERE\n  \#{1} \\n \#{2}\n  HERE", StringInterpolation.new([1.int32, " \n ".string, 2.int32] of ASTNode)
    it_parses "<<-HERE\nHERE", "".string_interpolation
    it_parses "<<-HERE1; <<-HERE2\nHERE1\nHERE2", ["".string_interpolation, "".string_interpolation] of ASTNode
    it_parses "<<-HERE1; <<-HERE2\nhere1\nHERE1\nHERE2", ["here1".string_interpolation, "".string_interpolation] of ASTNode
    it_parses "<<-HERE1; <<-HERE2\nHERE1\nhere2\nHERE2", ["".string_interpolation, "here2".string_interpolation] of ASTNode
    assert_syntax_error "<<-HERE\n   One\nwrong\n  Zero\n  HERE", "heredoc line must have an indent greater than or equal to 2", 3, 1
    assert_syntax_error "<<-HERE\n   One\n wrong\n  Zero\n  HERE", "heredoc line must have an indent greater than or equal to 2", 3, 1
    assert_syntax_error "<<-HERE\n   One\n \#{1}\n  Zero\n  HERE", "heredoc line must have an indent greater than or equal to 2", 3, 1
    assert_syntax_error "<<-HERE\n   One\n  \#{1}\n wrong\n  HERE", "heredoc line must have an indent greater than or equal to 2", 4, 1
    assert_syntax_error "<<-HERE\n   One\n  \#{1}\n wrong\#{1}\n  HERE", "heredoc line must have an indent greater than or equal to 2", 4, 1
    assert_syntax_error "<<-HERE\n One\n  \#{1}\n  HERE", "heredoc line must have an indent greater than or equal to 2", 2, 1
    assert_syntax_error %("\#{<<-HERE}"\nHERE), "heredoc cannot be used inside interpolation"
    assert_syntax_error %("foo" "bar")

    it_parses "<<-'HERE'\n  hello \\n world\n  \#{1}\n  HERE", "hello \\n world\n\#{1}".string_interpolation
    assert_syntax_error "<<-'HERE\n", "expecting closing single quote"

    it_parses "<<-'HERE COMES HEREDOC'\n  hello \\n world\n  \#{1}\n  HERE COMES HEREDOC", "hello \\n world\n\#{1}".string_interpolation

    it_parses "<<-EOF.x\n  foo\nEOF", Call.new("  foo".string_interpolation, "x")
    it_parses "<<-'EOF'.x\n  foo\nEOF", Call.new("  foo".string_interpolation, "x")

    assert_syntax_error "<<-FOO\n1\nFOO.bar", "Unterminated heredoc: can't find \"FOO\" anywhere before the end of file"
    assert_syntax_error "<<-FOO\n1\nFOO + 2", "Unterminated heredoc: can't find \"FOO\" anywhere before the end of file"

    it_parses "<<-FOO\n\t1\n\tFOO", "1".string_interpolation
    it_parses "<<-FOO\n \t1\n \tFOO", "1".string_interpolation
    it_parses "<<-FOO\n \t 1\n \t FOO", "1".string_interpolation
    it_parses "<<-FOO\n\t 1\n\t FOO", "1".string_interpolation

    it_parses "x, y = <<-FOO, <<-BAR\nhello\nFOO\nworld\nBAR",
      MultiAssign.new(["x".var, "y".var] of ASTNode, ["hello".string_interpolation, "world".string_interpolation] of ASTNode)

    it_parses "x, y, z = <<-FOO, <<-BAR, <<-BAZ\nhello\nFOO\nworld\nBAR\n!\nBAZ",
      MultiAssign.new(["x".var, "y".var, "z".var] of ASTNode, ["hello".string_interpolation, "world".string_interpolation, "!".string_interpolation] of ASTNode)

    it_parses "enum Foo; A\nB; C\nD = 1; end", EnumDef.new("Foo".path, [Arg.new("A"), Arg.new("B"), Arg.new("C"), Arg.new("D", 1.int32)] of ASTNode)
    it_parses "enum Foo; A = 1; B; end", EnumDef.new("Foo".path, [Arg.new("A", 1.int32), Arg.new("B")] of ASTNode)
    it_parses "enum Foo : UInt16; end", EnumDef.new("Foo".path, base_type: "UInt16".path)
    it_parses "enum Foo : UInt16 ; end", EnumDef.new("Foo".path, base_type: "UInt16".path)
    it_parses "enum Foo : UInt16 # comment\nend", EnumDef.new("Foo".path, base_type: "UInt16".path)
    it_parses "enum Foo; def foo; 1; end; end", EnumDef.new("Foo".path, [Def.new("foo", body: 1.int32)] of ASTNode)
    it_parses "enum Foo; A = 1\ndef foo; 1; end; end", EnumDef.new("Foo".path, [Arg.new("A", 1.int32), Def.new("foo", body: 1.int32)] of ASTNode)
    it_parses "enum Foo; A = 1\ndef foo; 1; end\ndef bar; 2; end\nend", EnumDef.new("Foo".path, [Arg.new("A", 1.int32), Def.new("foo", body: 1.int32), Def.new("bar", body: 2.int32)] of ASTNode)
    it_parses "enum Foo; A = 1\ndef self.foo; 1; end\nend", EnumDef.new("Foo".path, [Arg.new("A", 1.int32), Def.new("foo", receiver: "self".var, body: 1.int32)] of ASTNode)
    it_parses "enum Foo::Bar; A = 1; end", EnumDef.new(Path.new("Foo", "Bar"), [Arg.new("A", 1.int32)] of ASTNode)

    it_parses "enum Foo; @@foo = 1\n A \n end", EnumDef.new("Foo".path, [Assign.new("@@foo".class_var, 1.int32), Arg.new("A")] of ASTNode)

    it_parses "enum Foo; private def foo; 1; end; end", EnumDef.new("Foo".path, [VisibilityModifier.new(Visibility::Private, Def.new("foo", body: 1.int32))] of ASTNode)
    it_parses "enum Foo; protected def foo; 1; end; end", EnumDef.new("Foo".path, [VisibilityModifier.new(Visibility::Protected, Def.new("foo", body: 1.int32))] of ASTNode)

    it_parses "enum Foo; {{1}}; end", EnumDef.new("Foo".path, [MacroExpression.new(1.int32)] of ASTNode)
    it_parses "enum Foo; {% if 1 %}2{% end %}; end", EnumDef.new("Foo".path, [MacroIf.new(1.int32, MacroLiteral.new("2"))] of ASTNode)

    it_parses "enum Foo; macro foo;end; end", EnumDef.new("Foo".path, [Macro.new("foo", [] of Arg, Expressions.new)] of ASTNode)

    it_parses "enum Foo; @[Bar]; end", EnumDef.new("Foo".path, [Annotation.new("Bar".path)] of ASTNode)

    assert_syntax_error "enum Foo; A B; end", "expecting ';', 'end' or newline after enum member"
    assert_syntax_error "enum Foo\n  A,   B,   C\nend\n", "expecting ';', 'end' or newline after enum member"

    it_parses "1.[](2)", Call.new(1.int32, "[]", 2.int32)
    it_parses "1.[]?(2)", Call.new(1.int32, "[]?", 2.int32)
    it_parses "1.[]=(2, 3)", Call.new(1.int32, "[]=", 2.int32, 3.int32)

    it_parses "a @b-1\nc", [Call.new("a", Call.new("@b".instance_var, "-", 1.int32)), "c".call] of ASTNode
    it_parses "4./(2)", Call.new(4.int32, "/", 2.int32)
    it_parses "foo[\n1\n]", Call.new("foo".call, "[]", 1.int32)
    it_parses "foo[\nfoo[\n1\n]\n]", Call.new("foo".call, "[]", Call.new("foo".call, "[]", 1.int32))

    it_parses "if (\ntrue\n)\n1\nend", If.new(Expressions.new([true.bool] of ASTNode), 1.int32)

    it_parses "my_def def foo\nloop do\nend\nend", Call.new("my_def", Def.new("foo", body: Call.new("loop", block: Block.new)))

    it_parses "foo(*{1})", Call.new("foo", Splat.new(TupleLiteral.new([1.int32] of ASTNode)))
    it_parses "foo *{1}", Call.new("foo", Splat.new(TupleLiteral.new([1.int32] of ASTNode)))

    it_parses "a.b/2", Call.new(Call.new("a".call, "b"), "/", 2.int32)
    it_parses "a.b /2/", Call.new("a".call, "b", regex("2"))
    it_parses "a.b / 2", Call.new(Call.new("a".call, "b"), "/", 2.int32)
    it_parses "a/b", Call.new("a".call, "/", "b".call)
    it_parses "T/1", Call.new("T".path, "/", 1.int32)
    it_parses "T::U/1", Call.new(Path.new(%w(T U)), "/", 1.int32)
    it_parses "::T/1", Call.new(Path.global("T"), "/", 1.int32)

    it_parses %(asm("nop" \n)), Asm.new("nop")
    it_parses %(asm("nop" : : )), Asm.new("nop")
    it_parses %(asm("nop" ::)), Asm.new("nop")
    it_parses %(asm("nop" :: : :)), Asm.new("nop")
    it_parses %(asm("nop" ::: :)), Asm.new("nop")
    it_parses %(asm("nop" ::::)), Asm.new("nop")
    it_parses %(asm("nop" : "a"(0))), Asm.new("nop", [AsmOperand.new("a", 0.int32)])
    it_parses %(asm("nop" : "a"(0) : "b"(1))), Asm.new("nop", [AsmOperand.new("a", 0.int32)], [AsmOperand.new("b", 1.int32)])
    it_parses %(asm("nop" : "a"(0) : "b"(1), "c"(2))), Asm.new("nop", [AsmOperand.new("a", 0.int32)], [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)])
    it_parses %(asm("nop" : "a"(0), "b"(1) : "c"(2), "d"(3))), Asm.new("nop", [AsmOperand.new("a", 0.int32), AsmOperand.new("b", 1.int32)], [AsmOperand.new("c", 2.int32), AsmOperand.new("d", 3.int32)])
    it_parses %(asm("nop" :: "b"(1), "c"(2))), Asm.new("nop", inputs: [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)])
    it_parses %(asm("nop" :: "b"(1), "c"(2) ::)), Asm.new("nop", inputs: [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)])
    it_parses %(asm(\n"nop"\n:\n"a"(0)\n:\n"b"(1),\n"c"(2)\n)), Asm.new("nop", [AsmOperand.new("a", 0.int32)], [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)])
    it_parses %(asm(\n"nop"\n:\n"a"(0),\n"b"(1)\n:\n"c"(2),\n"d"(3)\n)), Asm.new("nop", [AsmOperand.new("a", 0.int32), AsmOperand.new("b", 1.int32)], [AsmOperand.new("c", 2.int32), AsmOperand.new("d", 3.int32)])
    it_parses %(asm("nop" :: "b"(1), "c"(2) : "eax", "ebx" : "volatile", "alignstack", "intel")), Asm.new("nop", inputs: [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)], clobbers: %w(eax ebx), volatile: true, alignstack: true, intel: true)
    it_parses %(asm("nop" :: "b"(1), "c"(2) : "eax", "ebx"\n: "volatile", "alignstack"\n,\n"intel"\n)), Asm.new("nop", inputs: [AsmOperand.new("b", 1.int32), AsmOperand.new("c", 2.int32)], clobbers: %w(eax ebx), volatile: true, alignstack: true, intel: true)
    it_parses %(asm("nop" :::: "volatile")), Asm.new("nop", volatile: true)
    it_parses %(asm("bl trap" :::: "unwind")), Asm.new("bl trap", can_throw: true)

    assert_syntax_error %q(asm("nop" ::: "#{foo}")), "interpolation not allowed in asm clobber"
    assert_syntax_error %q(asm("nop" :::: "#{volatile}")), "interpolation not allowed in asm option"
    assert_syntax_error %q(asm("" ::: ""(var))), %{unexpected token: "("}
    assert_syntax_error %q(asm("" : 1)), %(unexpected token: "1")

    it_parses "foo begin\nbar do\nend\nend", Call.new("foo", Expressions.new([Call.new("bar", block: Block.new)] of ASTNode))
    it_parses "foo 1.bar do\nend", Call.new("foo", args: [Call.new(1.int32, "bar")] of ASTNode, block: Block.new)
    it_parses "return 1.bar do\nend", Return.new(Call.new(1.int32, "bar", block: Block.new))

    %w(
      begin nil true false yield with abstract
      def macro require case select if unless include
      extend class struct module enum while until return
      next break lib fun alias pointerof sizeof
      instance_sizeof offsetof typeof private protected asm
      end self in do else elsif when rescue ensure
    ).each do |keyword|
      it_parses "#{keyword} : Int32", TypeDeclaration.new(keyword.var, "Int32".path)
      it_parses "property #{keyword} : Int32", Call.new("property", TypeDeclaration.new(keyword.var, "Int32".path))
    end

    it_parses "call(foo : A, end : B)", Call.new("call", [TypeDeclaration.new("foo".var, "A".path), TypeDeclaration.new("end".var, "B".path)] of ASTNode)
    it_parses "call foo : A, end : B", Call.new("call", [TypeDeclaration.new("foo".var, "A".path), TypeDeclaration.new("end".var, "B".path)] of ASTNode)

    it_parses "case :foo; when :bar; 2; end", Case.new("foo".symbol, [When.new(["bar".symbol] of ASTNode, 2.int32)], else: nil, exhaustive: false)

    it_parses "Foo.foo(count: 3).bar { }", Call.new(Call.new("Foo".path, "foo", named_args: [NamedArgument.new("count", 3.int32)]), "bar", block: Block.new)

    it_parses %(
      class Foo
        def bar
          print as Foo
        end
      end
    ), ClassDef.new("Foo".path, Def.new("bar", body: Call.new("print", Cast.new(Var.new("self"), "Foo".path))))

    assert_syntax_error "a = a", "can't use variable name 'a' inside assignment to variable 'a'"

    assert_syntax_error "{{ {{ 1 }} }}", "can't nest macro expressions"
    assert_syntax_error "{{ {% begin %} }}", "can't nest macro expressions"

    it_parses "Foo?", Iyi::Generic.new(Path.global("Union"), ["Foo".path, Path.global("Nil")] of ASTNode)
    it_parses "Foo::Bar?", Iyi::Generic.new(Path.global("Union"), [Path.new(%w(Foo Bar)), Path.global("Nil")] of ASTNode)
    it_parses "Foo(T)?", Iyi::Generic.new(Path.global("Union"), [Generic.new("Foo".path, ["T".path] of ASTNode), Path.global("Nil")] of ASTNode)
    it_parses "Foo??", Iyi::Generic.new(Path.global("Union"), [
      Iyi::Generic.new(Path.global("Union"), ["Foo".path, Path.global("Nil")] of ASTNode),
      Path.global("Nil"),
    ] of ASTNode)

    it_parses "{1 => 2 / 3}", HashLiteral.new([HashLiteral::Entry.new(1.int32, Call.new(2.int32, "/", 3.int32))])
    it_parses "a { |x| x } / b", Call.new(Call.new("a", block: Block.new(args: ["x".var], body: "x".var)), "/", "b".call)

    it_parses "1 if /x/", If.new(RegexLiteral.new("x".string), 1.int32)

    it_parses "foo bar.baz(1) do\nend", Call.new("foo", args: [Call.new("bar".call, "baz", 1.int32)] of ASTNode, block: Block.new)

    it_parses "1 rescue 2 if 3", If.new(3.int32, ExceptionHandler.new(1.int32, [Rescue.new(2.int32)]))
    it_parses "1 ensure 2 if 3", If.new(3.int32, ExceptionHandler.new(1.int32, ensure: 2.int32))

    it_parses "yield foo do\nend", Yield.new([Call.new("foo", block: Block.new)] of ASTNode)

    it_parses "x.y=(1).to_s", Call.new("x".call, "y=", Call.new(Expressions.new([1.int32] of ASTNode), "to_s"))

    it_parses "1 ** -x", Call.new(1.int32, "**", Call.new("x".call, "-"))

    it_parses "foo.Bar", Call.new("foo".call, "Bar")

    [{'(', ')'}, {'[', ']'}, {'<', '>'}, {'{', '}'}, {'|', '|'}].each do |open, close|
      it_parses "{% begin %}%#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%#{open} %s #{close}"))
      it_parses "{% begin %}%q#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%q#{open} %s #{close}"))
      it_parses "{% begin %}%Q#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%Q#{open} %s #{close}"))
      it_parses "{% begin %}%i#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%i#{open} %s #{close}"))
      it_parses "{% begin %}%w#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%w#{open} %s #{close}"))
      it_parses "{% begin %}%x#{open} %s #{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%x#{open} %s #{close}"))
      it_parses "{% begin %}%r#{open}\\A#{close}{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%r#{open}\\A#{close}"))
    end

    it_parses "{% begin %}%-{% end %}", MacroIf.new(true.bool, MacroLiteral.new("%-"))

    it_parses %(foo(bar:"a", baz:"b")), Call.new("foo", named_args: [NamedArgument.new("bar", "a".string), NamedArgument.new("baz", "b".string)])
    it_parses %(foo(bar:a, baz:b)), Call.new("foo", named_args: [NamedArgument.new("bar", "a".call), NamedArgument.new("baz", "b".call)])
    it_parses %({foo:"a", bar:"b"}), NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("foo", "a".string), NamedTupleLiteral::Entry.new("bar", "b".string)])
    it_parses %({foo:'a', bar:'b'}), NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("foo", CharLiteral.new('a')), NamedTupleLiteral::Entry.new("bar", CharLiteral.new('b'))])
    it_parses %({foo:a, bar:b}), NamedTupleLiteral.new([NamedTupleLiteral::Entry.new("foo", "a".call), NamedTupleLiteral::Entry.new("bar", "b".call)])

    assert_syntax_error "return do\nend", %(unexpected token: "do")

    # #237
    describe "`class`, `module`, `def`, etc. inside a `def`" do
      assert_syntax_error "def foo\ndef\nend"
      assert_syntax_error "def foo\nmacro\nend"
      assert_syntax_error "def foo\nclass\nend"
      assert_syntax_error "def foo\nstruct\nend"
      assert_syntax_error "def foo\nmodule\nend"
      assert_syntax_error "def foo\nfun\nend"
      assert_syntax_error "def foo\nalias\nend"
      assert_syntax_error "def foo\nabstract\nend"
      assert_syntax_error "def foo\ninclude\nend"
      assert_syntax_error "def foo\nextend\nend"
      assert_syntax_error "def foo\nlib\nend"
    end

    assert_syntax_error "def foo(x = 1, y); end",
      "parameter must have a default value"

    assert_syntax_error " [1, 2, 3 end"
    assert_syntax_error " {1 => end"

    assert_syntax_error " {1, 2, 3 end"
    assert_syntax_error " (1, 2, 3 end",
      "unterminated parenthesized expression", 1, 2

    assert_syntax_error "foo(1, 2, 3 end",
      "expecting token ')', not 'end'", 1, 13

    assert_syntax_error "foo(foo(&.block)",
      "expecting token ')', not 'EOF'", 1, 17

    assert_syntax_error "case when .foo? then 1; end"
    assert_syntax_error "macro foo;{%end};end"
    assert_syntax_error "foo {1, 2}", %(unexpected token: ",")
    assert_syntax_error "pointerof(self)", "can't take address of self"
    assert_syntax_error "def foo 1; end"

    assert_syntax_error %<{"x": [] of Int32,\n}\n1.foo(>, "unterminated call", 3, 6

    assert_syntax_error "def foo x y; end", "parentheses are mandatory for def parameters"
    assert_syntax_error "macro foo(x y z); end"
    assert_syntax_error "macro foo x y; end", "parentheses are mandatory for macro parameters"
    assert_syntax_error "macro foo *y;end", "parentheses are mandatory for macro parameters"
    assert_syntax_error %(macro foo x; 1 + 2; end), "parentheses are mandatory for macro parameters"
    assert_syntax_error %(macro foo x\n 1 + 2; end), "parentheses are mandatory for macro parameters"

    assert_syntax_error "1 2", %(unexpected token: "2")
    assert_syntax_error "macro foo(*x, *y); end", %(unexpected token: "*")

    assert_syntax_error "foo x: 1, x: 1", "duplicated named argument: x", 1, 11

    assert_syntax_error "def foo(x, x); end", "duplicated def parameter name: x", 1, 12
    assert_syntax_error "def foo(x y, x z); end", "duplicated def parameter external name: x", 1, 14
    assert_syntax_error "class Foo(T, T); end", "duplicated type parameter name: T", 1, 14
    assert_syntax_error "->(x : Int32, x : Int32) {}", "duplicated proc literal parameter name: x", 1, 15
    assert_syntax_error "foo { |x, x| }", "duplicated block parameter name: x", 1, 11
    assert_syntax_error "foo { |x, (x)| }", "duplicated block parameter name: x", 1, 12
    assert_syntax_error "foo { |(x, x)| }", "duplicated block parameter name: x", 1, 12

    assert_syntax_error "def foo(*x, **x); end", "duplicated def parameter name: x"
    assert_syntax_error "def foo(*x, &x); end", "duplicated def parameter name: x"
    assert_syntax_error "def foo(**x, &x); end", "duplicated def parameter name: x"
    assert_syntax_error "def foo(x, **x); end", "duplicated def parameter name: x"

    assert_syntax_error "fun foo(x : Int32, x : Int64); end", "duplicated fun parameter name: x"
    assert_syntax_error "lib Foo; fun foo(x : Int32, x : Int64); end", "duplicated fun parameter name: x"

    assert_syntax_error "Set {1, 2, 3} of Int32"
    assert_syntax_error "Hash {foo: 1} of Int32 => Int32"
    assert_syntax_error "enum Foo < UInt16; end"
    assert_syntax_error "foo(1 2)"
    assert_syntax_error %(foo("bar" "baz"))

    assert_syntax_error "@:Foo"

    assert_syntax_error "false foo"
    assert_syntax_error "nil foo"
    assert_syntax_error "'a' foo"
    assert_syntax_error %("hello" foo)
    assert_syntax_error %(:bar foo)
    assert_syntax_error "1 foo"
    assert_syntax_error "1 then"
    assert_syntax_error "return 1 foo"
    assert_syntax_error "return false foo"

    assert_syntax_error "a = 1; b = 2; a, b += 1, 2"

    assert_syntax_error "lib LibC\n$Errno : Int32\nend", "external variables must start with lowercase, use for example `$errno = Errno : Int32`"

    assert_syntax_error "a += 1",
      "'+=' before definition of 'a'"
    assert_syntax_error "self = 1",
      "can't change the value of self"
    assert_syntax_error "self += 1",
      "can't change the value of self"
    assert_syntax_error "FOO, BAR = 1, 2",
      "Multiple assignment is not allowed for constants"
    assert_syntax_error "self, x = 1, 2",
      "can't change the value of self"
    assert_syntax_error "x, self = 1, 2",
      "can't change the value of self"
    assert_syntax_error "::foo = 1",
      "`::foo` is not a variable"
    assert_syntax_error "foo = 1\n::\nfoo = 2",
      "`::foo` is not a variable"
    assert_syntax_error "foo = 1; ::foo += 1",
      "`::foo` is not a variable"
    assert_syntax_error "::foo, bar = 1, 2",
      "`::foo` is not a variable"
    it_parses "foo = 1; ::foo + 1", [Assign.new("foo".var, 1.int32), Call.new(Call.new("foo", global: true), "+", 1.int32)]

    assert_syntax_error "macro foo(x : Int32); end"

    # iyi: pcre2 is off the compiler, so the parser no longer validates a
    # pattern it cannot promise semantics for (SPEC.md III.10). An invalid
    # pattern now fails where it is used: the macro engine refuses it by name,
    # a `.cr` program's own Regex raises at startup, a `.iyi` literal is
    # refused by the expander.
    it_parses "/foo)/", regex("foo)")
    assert_syntax_error "def =\nend"
    assert_syntax_error "def foo; A = 1; end", "dynamic constant assignment. Constants can only be declared at the top level or inside other types."
    assert_syntax_error "{1, ->{ |x| x } }", "unexpected token: \"|\", proc literals specify their parameters like this: ->(x : Type) { ... }"
    assert_syntax_error "{1, ->do\n|x| x\end }", "unexpected token: \"|\", proc literals specify their parameters like this: ->(x : Type) { ... }"
    assert_syntax_error "{1, ->{ |_| x } }", "unexpected token: \"|\", proc literals specify their parameters like this: ->(param : Type) { ... }"

    # #2874
    assert_syntax_error "A = B = 1", "dynamic constant assignment"
    assert_syntax_error "A = (B = 1)", "dynamic constant assignment"
    assert_syntax_error "A = foo(B = 1)", "dynamic constant assignment"
    assert_syntax_error "A = foo { B = 1 }", "dynamic constant assignment"
    assert_syntax_error "A = begin; B = 1; end", "dynamic constant assignment"
    assert_syntax_error "A = begin; 1; rescue; B = 1; end", "dynamic constant assignment"
    assert_syntax_error "A = begin; 1; rescue; 1; else; B = 1; end", "dynamic constant assignment"
    assert_syntax_error "A = begin; 1; ensure; B = 1; end", "dynamic constant assignment"

    assert_syntax_error "1 while 3", "trailing `while` is not supported"
    assert_syntax_error "1 until 3", "trailing `until` is not supported"
    assert_syntax_error "x++", "postfix increment is not supported, use `exp += 1`"
    assert_syntax_error "x--", "postfix decrement is not supported, use `exp -= 1`"
    assert_syntax_error "if 1 == 1 a; end", "unexpected token"
    assert_syntax_error "unless 1 == 1 a; end", "unexpected token"
    assert_syntax_error "while 1 == 1 a; end", "unexpected token"
    assert_syntax_error "case 1 == 1 a; when 2; end", "unexpected token"
    assert_syntax_error "case 1 == 1; when 2 a; end", "unexpected token"

    assert_syntax_error %(class Foo; require "bar"; end), "can't require inside type declarations"
    assert_syntax_error %(module Foo; require "bar"; end), "can't require inside type declarations"
    assert_syntax_error %(def foo; require "bar"; end), "can't require inside def"

    assert_syntax_error "def foo(x: Int32); end", "space required before colon in type restriction"
    assert_syntax_error "def foo(x :Int32); end", "space required after colon in type restriction"

    assert_syntax_error "def f end", %(unexpected token: "end" (expected ";" or newline))

    assert_syntax_error "fun foo\nclass", "can't define class inside fun"
    assert_syntax_error "fun foo\nFoo = 1", "dynamic constant assignment"

    assert_syntax_error %([\n"foo"\n"bar"\n])
    it_parses "[\n1\n]", ArrayLiteral.new([1.int32] of ASTNode)
    it_parses "[\n1,2\n]", ArrayLiteral.new([1.int32, 2.int32] of ASTNode)

    assert_syntax_error %({\n1 => 2\n3 => 4\n})
    assert_syntax_error %({\n1 => 2, 3 => 4\n5 => 6})

    assert_syntax_error %({\n"foo"\n"bar"\n})

    assert_syntax_error %(
      lib LibFoo
        fun foo(x : Int32
              y : Float64)
      end
      )

    assert_syntax_error <<-CODE, "invalid trailing comma in call", line: 2, column: 8
      if 1
        foo 1,
      end
      CODE

    assert_syntax_error "foo 1,", "invalid trailing comma in call", line: 1, column: 6

    assert_syntax_error "def foo:String\nend", "a space is mandatory between ':' and return type"
    assert_syntax_error "def foo :String\nend", "a space is mandatory between ':' and return type"
    assert_syntax_error "def foo():String\nend", "a space is mandatory between ':' and return type"
    assert_syntax_error "def foo() :String\nend", "a space is mandatory between ':' and return type"

    assert_syntax_error "foo.responds_to?"

    assert_syntax_error "foo :: Foo"
    assert_syntax_error "@foo :: Foo"
    assert_syntax_error "@@foo :: Foo"
    assert_syntax_error "$foo :: Foo"

    assert_syntax_error "def foo(var : Foo+); end"

    describe "`&&` and `||` are not methods" do
      assert_syntax_error "foo.&&"
      assert_syntax_error "foo.&&()"
      assert_syntax_error "foo &.&&"
      assert_syntax_error "foo &.&&()"

      assert_syntax_error "foo.||"
      assert_syntax_error "foo.||()"
      assert_syntax_error "foo &.||"
      assert_syntax_error "foo &.||()"
    end

    describe "redefine pseudo-method" do
      assert_syntax_error "def !; end", "'!' is a pseudo-method and can't be redefined"
      assert_syntax_error "def is_a?; end", "'is_a?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def as; end", "'as' is a pseudo-method and can't be redefined"
      assert_syntax_error "def as?; end", "'as?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def responds_to?; end", "'responds_to?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def nil?; end", "'nil?' is a pseudo-method and can't be redefined"

      assert_syntax_error "def self.!; end", "'!' is a pseudo-method and can't be redefined"
      assert_syntax_error "def self.is_a?; end", "'is_a?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def self.as; end", "'as' is a pseudo-method and can't be redefined"
      assert_syntax_error "def self.as?; end", "'as?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def self.responds_to?; end", "'responds_to?' is a pseudo-method and can't be redefined"
      assert_syntax_error "def self.nil?; end", "'nil?' is a pseudo-method and can't be redefined"

      assert_syntax_error "macro is_a?; end", "'is_a?' is a pseudo-method and can't be redefined"
      assert_syntax_error "macro as; end", "'as' is a pseudo-method and can't be redefined"
      assert_syntax_error "macro as?; end", "'as?' is a pseudo-method and can't be redefined"
      assert_syntax_error "macro responds_to?; end", "'responds_to?' is a pseudo-method and can't be redefined"
      assert_syntax_error "macro nil?; end", "'nil?' is a pseudo-method and can't be redefined"
    end

    assert_syntax_error "Foo{one: :two, three: :four}", "can't use named tuple syntax for Hash-like literal"
    assert_syntax_error "{one: :two, three: :four} of Symbol => Symbol"
    assert_syntax_error %(Hash{"foo": 1}), "can't use named tuple syntax for Hash-like literal"
    assert_syntax_error %(Hash{"foo": 1, "bar": 2}), "can't use named tuple syntax for Hash-like literal"

    assert_syntax_error "{foo: 1\nbar: 2}"
    assert_syntax_error "{foo: 1, bar: 2\nbaz: 3}"

    assert_syntax_error "'''", "invalid empty char literal"

    assert_syntax_error "def foo(*args = 1); end", "splat parameter can't have default value"
    assert_syntax_error "def foo(**args = 1); end", "double splat parameter can't have default value"

    assert_syntax_error "require 1", "expected string literal for require"
    assert_syntax_error %(def foo("bar \#{1} qux" y); y; end), "interpolation not allowed in external name"

    assert_syntax_error "def Foo(Int32).bar;end"

    assert_syntax_error "[\n]", "for empty arrays use '[] of ElementType'"
    assert_syntax_error "[1 1]"
    assert_syntax_error "{\n}", "for empty hashes use '{} of KeyType => ValueType'"
    assert_syntax_error "{1 => 2 3 => 4}"
    assert_syntax_error "{1 => 2, 3 => 4 5 => 6}"
    assert_syntax_error "{a: 1 b: 2}"
    assert_syntax_error "{a: 1, b: 2 c: 3}"
    assert_syntax_error "{1 2}"
    assert_syntax_error "{1, 2 3}"
    assert_syntax_error "(1, 2 3)"
    assert_syntax_error "Foo(T U)"
    assert_syntax_error "Foo(T, U V)"
    assert_syntax_error "class Foo(T U)"
    assert_syntax_error "class Foo(T, U V)"
    assert_syntax_error "->(x y) { }"
    assert_syntax_error "->(x, y z) { }"

    assert_syntax_error "x[1:-2]"

    assert_syntax_error "1 ? : 2 : 3"

    assert_syntax_error %(def foo("bar");end), "expected parameter internal name"

    it_parses "{[] of Foo, Bar::Baz.new}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new(Path.new(%w[Bar Baz]), "new")] of ASTNode)
    it_parses "{[] of Foo, ::Bar::Baz.new}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new(Path.new(%w[Bar Baz], global: true), "new")] of ASTNode)
    it_parses "{[] of Foo, Bar::Baz + 2}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new(Path.new(%w[Bar Baz]), "+", [2.int32] of ASTNode)] of ASTNode)
    it_parses "{[] of Foo, Bar::Baz * 2}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new(Path.new(%w[Bar Baz]), "*", [2.int32] of ASTNode)] of ASTNode)
    it_parses "{[] of Foo, Bar::Baz ** 2}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new(Path.new(%w[Bar Baz]), "**", [2.int32] of ASTNode)] of ASTNode)
    it_parses "{[] of Foo, ::foo}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new("foo", global: true)] of ASTNode)
    it_parses "{[] of Foo, self.foo}", TupleLiteral.new([ArrayLiteral.new([] of ASTNode, "Foo".path), Call.new("self".var, "foo")] of ASTNode)

    it_parses <<-'CODE', Macro.new("foo", body: Expressions.new([MacroLiteral.new("  <<-FOO\n    \#{ "), MacroVar.new("var"), MacroLiteral.new(" }\n  FOO\n")] of ASTNode))
      macro foo
        <<-FOO
          #{ %var }
        FOO
      end
      CODE

    it_parses <<-'CODE', Macro.new("foo", body: MacroLiteral.new("  <<-FOO, <<-BAR + \"\"\n  FOO\n  BAR\n"))
      macro foo
        <<-FOO, <<-BAR + ""
        FOO
        BAR
      end
      CODE

    it_parses <<-'CODE', Macro.new("foo", body: MacroLiteral.new("  <<-FOO\n    %foo\n  FOO\n"))
      macro foo
        <<-FOO
          %foo
        FOO
      end
      CODE

    it_parses "macro foo; bar class: 1; end", Macro.new("foo", body: MacroLiteral.new(" bar class: 1; "))

    assert_syntax_error "lib Foo%end", "expecting any of these tokens: ;, NEWLINE, SPACE (not '%')"

    it_parses %(class Foo "a" end), ClassDef.new("Foo".path, ["a".string] of ASTNode)
    it_parses "class Foo 'a' end", ClassDef.new("Foo".path, [CharLiteral.new('a')] of ASTNode)
    it_parses "class Foo [1] end", ClassDef.new("Foo".path, [([1.int32] of ASTNode).array] of ASTNode)
    it_parses "class Foo {1} end", ClassDef.new("Foo".path, [TupleLiteral.new([1.int32] of ASTNode)] of ASTNode)
    it_parses "class Foo ->{} end", ClassDef.new("Foo".path, [ProcLiteral.new(Def.new("->"))] of ASTNode)
    it_parses "class Foo ->(x : Bar){} end", ClassDef.new("Foo".path, [ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Bar".path)]))] of ASTNode)
    it_parses "class Foo :Bar end", ClassDef.new("Foo".path, ["Bar".symbol] of ASTNode)
    it_parses "class Foo :bar end", ClassDef.new("Foo".path, ["bar".symbol] of ASTNode)
    it_parses "class Foo %x() end", ClassDef.new("Foo".path, [Call.new(nil, "`", "".string)] of ASTNode)
    it_parses "class Foo %w() end", ClassDef.new("Foo".path, [([] of ASTNode).array_of(Path.global("String"))] of ASTNode)
    it_parses "class Foo %() end", ClassDef.new("Foo".path, ["".string] of ASTNode)
    it_parses "class Foo < Bar :Qux end", ClassDef.new("Foo".path, ["Qux".symbol] of ASTNode, "Bar".path)
    it_parses "class Foo include Bar end", ClassDef.new("Foo".path, [Include.new("Bar".path)] of ASTNode)

    it_parses %(struct Foo "a" end), ClassDef.new("Foo".path, ["a".string] of ASTNode, struct: true)
    it_parses "struct Foo 'a' end", ClassDef.new("Foo".path, [CharLiteral.new('a')] of ASTNode, struct: true)
    it_parses "struct Foo [1] end", ClassDef.new("Foo".path, [([1.int32] of ASTNode).array] of ASTNode, struct: true)
    it_parses "struct Foo {1} end", ClassDef.new("Foo".path, [TupleLiteral.new([1.int32] of ASTNode)] of ASTNode, struct: true)
    it_parses "struct Foo ->{} end", ClassDef.new("Foo".path, [ProcLiteral.new(Def.new("->"))] of ASTNode, struct: true)
    it_parses "struct Foo ->(x : Bar){} end", ClassDef.new("Foo".path, [ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Bar".path)]))] of ASTNode, struct: true)
    it_parses "struct Foo :Bar end", ClassDef.new("Foo".path, ["Bar".symbol] of ASTNode, struct: true)
    it_parses "struct Foo :bar end", ClassDef.new("Foo".path, ["bar".symbol] of ASTNode, struct: true)
    it_parses "struct Foo %x() end", ClassDef.new("Foo".path, [Call.new(nil, "`", "".string)] of ASTNode, struct: true)
    it_parses "struct Foo %w() end", ClassDef.new("Foo".path, [([] of ASTNode).array_of(Path.global("String"))] of ASTNode, struct: true)
    it_parses "struct Foo %() end", ClassDef.new("Foo".path, ["".string] of ASTNode, struct: true)
    it_parses "struct Foo < Bar :Qux end", ClassDef.new("Foo".path, ["Qux".symbol] of ASTNode, "Bar".path, struct: true)
    it_parses "struct Foo include Bar end", ClassDef.new("Foo".path, [Include.new("Bar".path)] of ASTNode, struct: true)

    it_parses %(module Foo "a" end), ModuleDef.new("Foo".path, ["a".string] of ASTNode)
    it_parses "module Foo 'a' end", ModuleDef.new("Foo".path, [CharLiteral.new('a')] of ASTNode)
    it_parses "module Foo [1] end", ModuleDef.new("Foo".path, [([1.int32] of ASTNode).array] of ASTNode)
    it_parses "module Foo {1} end", ModuleDef.new("Foo".path, [TupleLiteral.new([1.int32] of ASTNode)] of ASTNode)
    it_parses "module Foo ->{} end", ModuleDef.new("Foo".path, [ProcLiteral.new(Def.new("->"))] of ASTNode)
    it_parses "module Foo ->(x : Bar){} end", ModuleDef.new("Foo".path, [ProcLiteral.new(Def.new("->", [Arg.new("x", restriction: "Bar".path)]))] of ASTNode)
    it_parses "module Foo :Bar end", ModuleDef.new("Foo".path, ["Bar".symbol] of ASTNode)
    it_parses "module Foo :bar end", ModuleDef.new("Foo".path, ["bar".symbol] of ASTNode)
    it_parses "module Foo %x() end", ModuleDef.new("Foo".path, [Call.new(nil, "`", "".string)] of ASTNode)
    it_parses "module Foo %w() end", ModuleDef.new("Foo".path, [([] of ASTNode).array_of(Path.global("String"))] of ASTNode)
    it_parses "module Foo %() end", ModuleDef.new("Foo".path, ["".string] of ASTNode)
    it_parses "module Foo include Bar end", ModuleDef.new("Foo".path, [Include.new("Bar".path)] of ASTNode)

    [
      {"annotation Foo", %w(; NEWLINE SPACE)},
      {"class Foo", %w(; NEWLINE SPACE)},
      {"class Foo < Bar", %w(; NEWLINE SPACE)},
      {"enum Foo", %w(; NEWLINE)},
      {"enum Foo : Int32", %w(; NEWLINE)},
      {"lib Foo", %w(; NEWLINE SPACE)},
      {"lib Foo; enum Bar", %w(; NEWLINE)},
      {"lib Foo; struct Bar", %w(; NEWLINE SPACE)},
      {"lib Foo; union Bar", %w(; NEWLINE SPACE)},
      {"module Foo", %w(; NEWLINE SPACE)},
      {"struct Foo", %w(; NEWLINE SPACE)},
    ].each do |(header, expected)|
      expected = expected.join ", "
      assert_syntax_error %(#{header}"a"), "expecting any of these tokens: #{expected} (not 'DELIMITER_START')"
      assert_syntax_error "#{header}'a'", "expecting any of these tokens: #{expected} (not 'a')"
      assert_syntax_error "#{header}[1]", "expecting any of these tokens: #{expected} (not '[')"
      assert_syntax_error "#{header}{1}", "expecting any of these tokens: #{expected} (not '{')"
      assert_syntax_error "#{header}{|a|a}", "expecting any of these tokens: #{expected} (not '{')"
      assert_syntax_error "#{header} {|a|a}"
      assert_syntax_error "#{header}->{}", "expecting any of these tokens: #{expected} (not '->')"
      assert_syntax_error "#{header}->(x : Qux){}", "expecting any of these tokens: #{expected} (not '->')"
      assert_syntax_error "#{header}:Qux", "expecting any of these tokens: #{expected} (not 'Qux')"
      assert_syntax_error "#{header}:qux", "expecting any of these tokens: #{expected} (not 'qux')"
      assert_syntax_error "#{header}%x()", "expecting any of these tokens: #{expected} (not 'DELIMITER_START')"
      assert_syntax_error "#{header}%w()", "expecting any of these tokens: #{expected} (not 'STRING_ARRAY_START')"
      assert_syntax_error "#{header}%()", "expecting any of these tokens: #{expected} (not 'DELIMITER_START')"
    end

    assert_syntax_error "foo.[]? = 1"
    assert_syntax_error "foo.[]? += 1"
    assert_syntax_error "foo[0]? = 1"
    assert_syntax_error "foo[0]? += 1"
    assert_syntax_error "foo.[0]? = 1"
    assert_syntax_error "foo.[0]? += 1"
    assert_syntax_error "foo &.[0]? = 1"
    assert_syntax_error "foo &.[0]? += 1"

    assert_syntax_error "foo &.[]?=(1)"
    assert_syntax_error "foo &.[]? = 1"
    assert_syntax_error "foo &.[]? 0 =(1)"
    assert_syntax_error "foo &.[]? 0 = 1"
    assert_syntax_error "foo &.[]?(0)=(1)"
    assert_syntax_error "foo &.[]?(0) = 1"
    assert_syntax_error "foo &.[] 0 =(1)"
    assert_syntax_error "foo &.[] 0 = 1"
    assert_syntax_error "foo &.[](0)=(1)"
    assert_syntax_error "foo &.[](0) = 1"

    assert_syntax_error "foo &.bar.[] 0 =(1)"
    assert_syntax_error "foo &.bar.[] 0 = 1"
    assert_syntax_error "foo &.bar.[](0)=(1)"
    assert_syntax_error "foo &.bar.[](0) = 1"

    describe "end locations" do
      assert_end_location "nil"
      assert_end_location "false"
      assert_end_location "123"
      assert_end_location "123.45"
      assert_end_location "'a'"
      assert_end_location ":foo"
      assert_end_location %("hello")
      assert_end_location "[1, 2]"
      assert_end_location "[] of Int32"
      assert_end_location "{a: 1}"
      assert_end_location "{} of Int32 => String"
      assert_end_location "1..3"
      assert_end_location "/foo/"
      assert_end_location "{1, 2}"
      assert_end_location "foo"
      assert_end_location "foo(1, 2)"
      assert_end_location "foo 1, 2"
      assert_end_location "Foo"
      assert_end_location "Foo(A)"
      assert_end_location "if 1; else; 2; end"
      assert_end_location "if 1; elseif; 2; end"
      assert_end_location "unless 1; 2; end"
      assert_end_location "a = 123"
      assert_end_location "a, b = 1, 2"
      assert_end_location "@foo"
      assert_end_location "foo.@foo"
      assert_end_location "@@foo"
      assert_end_location "a && b"
      assert_end_location "a || b"
      assert_end_location "def foo; end"
      assert_end_location "def foo; 1; end"
      assert_end_location "def foo; rescue ex; end"
      assert_end_location "abstract def foo"
      assert_end_location "abstract def foo : Int32"
      assert_end_location "begin; 1; end"
      assert_end_location "class Foo; end"
      assert_end_location "struct Foo; end"
      assert_end_location "module Foo; end"
      assert_end_location "alias Foo = Bar"
      assert_end_location "->{ }"
      assert_end_location "macro foo;end"
      assert_end_location "macro foo; 123; end"
      assert_end_location "!foo"
      assert_end_location "pointerof(@foo)"
      assert_end_location "sizeof(Foo)"
      assert_end_location "offsetof(Foo, @a)"
      assert_end_location "offsetof({X, Y}, 1)"
      assert_end_location "typeof(1)"
      assert_end_location "1 if 2"
      assert_end_location "while 1; end"
      assert_end_location "return"
      assert_end_location "return 1"
      assert_end_location "yield"
      assert_end_location "yield 1"
      assert_end_location "include Foo"
      assert_end_location "extend Foo"
      assert_end_location "1.as(Int32)"
      assert_end_location "puts obj.foo"
      assert_end_location "a, b = 1, 2 if 3"
      assert_end_location "abstract def foo(x)"
      assert_end_location "::foo"
      assert_end_location "foo.[0] = 1"
      assert_end_location "x : Foo(A, *B, C)"
      assert_end_location "Int[8]?"
      assert_end_location "[1, 2,]"
      assert_end_location "foo(\n  &.block\n)", line_number: 3, column_number: 1
      assert_end_location "foo.bar(x) do; end"
      assert_end_location "foo(bar: 123)"
      assert_end_location "foo bar: 123"
      assert_end_location "f foo(bar: 123)"
      assert_end_location "f(foo bar: 123)"
      assert_end_location "f foo bar: 123"
      assert_end_location "f foo(x: 123, &.bar)"
      assert_end_location "f foo x: 123, &.bar"
      assert_end_location "%w(one two)"
      assert_end_location "{%\nif foo\n  bar\n end\n%}", line_number: 5, column_number: 2
      assert_end_location "foo bar, out baz"
      assert_end_location "Foo?"
      assert_end_location "foo : Foo.class"
      assert_end_location "foo : Foo?"
      assert_end_location "foo : Foo*"
      assert_end_location "foo : Foo**"
      assert_end_location "foo : Foo[42]"
      assert_end_location "foo ->bar"
      assert_end_location "foo ->bar="
      assert_end_location "foo ->self.bar"
      assert_end_location "foo ->self.bar="
      assert_end_location "foo ->Bar.baz"
      assert_end_location "foo ->Bar.baz="
      assert_end_location "foo ->@bar.baz"
      assert_end_location "foo ->@bar.baz="
      assert_end_location "foo ->@@bar.baz"
      assert_end_location "foo ->@@bar.baz="
      assert_end_location "foo ->bar(Baz)"
      assert_end_location "foo *bar"
      assert_end_location "foo **bar"
      assert_end_location "Foo { 1 }"
      assert_end_location "foo.!"
      assert_end_location "foo.!()"
      assert_end_location "f.x = foo"
      assert_end_location "f.x=(*foo)"
      assert_end_location "f.x=(foo).bar"
      assert_end_location "x : Foo ->"
      assert_end_location "x : Foo -> Bar"
      assert_end_location %(require "foo")
      assert_end_location "begin; 1; 2; 3; end"
      assert_end_location "1.."
      assert_end_location "foo.responds_to?(:foo)"
      assert_end_location "foo.responds_to? :foo"
      assert_end_location "foo.nil?"
      assert_end_location "foo.nil?(  )"
      assert_end_location "@a = uninitialized Foo"
      assert_end_location "@@a = uninitialized Foo"
      assert_end_location "1 rescue 2"
      assert_end_location "1 ensure 2"
      assert_end_location "foo.bar= *baz"
      assert_end_location "case :foo; when :bar; 2; end"
      assert_end_location %(asm("nop" ::))
      assert_end_location "select; when foo; 2; end"
      assert_end_location %("hello "\\\n"world"), line_number: 2, column_number: 7
      assert_end_location "foo(&.bar)"
      assert_end_location "foo &.bar"
      assert_end_location("foo &.bar = baz")
      assert_end_location("foo &.[bar] = baz")
      assert_end_location "foo(&bar)"
      assert_end_location "foo &bar"
    end

    assert_syntax_error %({"a" : 1}), "space not allowed between named argument name and ':'"
    assert_syntax_error %({"a": 1, "b" : 2}), "space not allowed between named argument name and ':'"

    assert_syntax_error "case x; when nil; 2; when nil; end", "duplicate when nil in case"
    assert_syntax_error "case x; when true; 2; when true; end", "duplicate when true in case"
    assert_syntax_error "case x; when 1; 2; when 1; end", "duplicate when 1 in case"
    assert_syntax_error "case x; when 'a'; 2; when 'a'; end", "duplicate when 'a' in case"
    assert_syntax_error %(case x; when "a"; 2; when "a"; end), %(duplicate when "a" in case)
    assert_syntax_error %(case x; when :a; 2; when :a; end), "duplicate when :a in case"
    assert_syntax_error %(case x; when {1, 2}; 2; when {1, 2}; end), "duplicate when {1, 2} in case"
    assert_syntax_error %(case x; when [1, 2]; 2; when [1, 2]; end), "duplicate when [1, 2] in case"
    assert_syntax_error %(case x; when 1..2; 2; when 1..2; end), "duplicate when 1..2 in case"
    assert_syntax_error %(case x; when /x/; 2; when /x/; end), "duplicate when /x/ in case"
    assert_syntax_error %(case x; when X; 2; when X; end), "duplicate when X in case"
    # iyi: two integers a double cannot tell apart are two whens.
    it "accepts whens on integers a double cannot tell apart" do
      node = parse("case x; when 36028797018963967_u64; 1; when 36028797018963968_u64; 2; end").as(Case)
      node.whens.size.should eq(2)
    end
    # iyi: a float literal past Float64's range is still a literal a set of
    # whens can hold; its hash raised `ArgumentError` in the parser.
    it "accepts a when on a float literal out of Float64's range" do
      node = parse("case x; when 1e400; 1; when 2.0; 2; end").as(Case)
      node.whens.size.should eq(2)
    end
    assert_syntax_error "case x; when 1e400; 2; when 1e400; end", "duplicate when 1e400 in case"
    assert_syntax_error "case x; when _; end", "'when _' is not supported, use 'else' block instead"
    assert_syntax_error "case x; when 1; when _; end", "'when _' is not supported, use 'else' block instead"
    assert_syntax_error "case x; when 1, _; end", "'when _' is not supported, use 'else' block instead"

    it_parses "%w{one  two}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{one\ntwo}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{one\ttwo}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{\n}", ([] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{one\\ two}", (["one two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{one{} two}", (["one{}".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{\\{one}", (["{one".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%w{one\\}}", (["one}".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one  two}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one\ntwo}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one\ttwo}", (["one".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{\n}", ([] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one\\ two}", (["one two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one{} two}", (["one{}".string, "two".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{\\{one}", (["{one".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one\\}}", (["one}".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one \#{\"two\"} three}", (["one".string, "two".string, "three".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one \#{%w(two three)} four}", (["one".string, StringInterpolation.new([(["two".string, "three".string] of ASTNode).array_of(Path.global("String"))] of ASTNode), "four".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W{one a\#{\"two\"}b three}", (["one".string, "atwob".string, "three".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%i(one\\ two)", (["one two".symbol] of ASTNode).array_of(Path.global("Symbol"))
    it_parses "%i{(one two)}", (["(one".symbol, "two)".symbol] of ASTNode).array_of(Path.global("Symbol"))
    it_parses "%i((one two))", (["(one".symbol, "two)".symbol] of ASTNode).array_of(Path.global("Symbol"))
    it_parses "%i(foo(bar) baz)", (["foo(bar)".symbol, "baz".symbol] of ASTNode).array_of(Path.global("Symbol"))
    it_parses "%i{foo\\nbar baz}", (["foo\\nbar".symbol, "baz".symbol] of ASTNode).array_of(Path.global("Symbol"))

    describe "literal escape" do
      it_parses_literal "a\nb", {
        "%q[" => "a\nb".string,
        "%Q[" => "a\nb".string,
        "%["  => "a\nb".string,
        "\""  => "a\nb".string,
        "%r[" => regex("a\nb"),
        "/"   => regex("a\nb"),
        "%x[" => command("a\nb"),
        "`"   => command("a\nb"),
        "%w[" => string_array("a".string, "b".string),
        "%W[" => string_array("a".string, "b".string),
        "%i[" => symbol_array("a".symbol, "b".symbol),
        ":\"" => "a\nb".symbol,
      }
      it_parses_literal "a\tb", {
        "%q[" => "a\tb".string,
        "%Q[" => "a\tb".string,
        "%["  => "a\tb".string,
        "%r[" => regex("a\tb"),
        "/"   => regex("a\tb"),
        "%x[" => command("a\tb"),
        "`"   => command("a\tb"),
        "%w[" => string_array("a".string, "b".string),
        "%W[" => string_array("a".string, "b".string),
        "%i[" => symbol_array("a".symbol, "b".symbol),
        ":\"" => "a\tb".symbol,
      }
      it_parses_literal "a\r\nb", {
        "%q[" => "a\r\nb".string,
        "%Q[" => "a\r\nb".string,
        "%["  => "a\r\nb".string,
        "\""  => "a\r\nb".string,
        "%r[" => regex("a\r\nb"),
        "/"   => regex("a\r\nb"),
        "%x[" => command("a\r\nb"),
        "`"   => command("a\r\nb"),
        "%w[" => string_array("a".string, "b".string),
        "%W[" => string_array("a".string, "b".string),
        "%i[" => symbol_array("a".symbol, "b".symbol),
        ":\"" => "a\r\nb".symbol,
      }
      it_parses_literal "a\\nb", {
        "%q[" => "a\\nb".string,
        "%Q[" => "a\nb".string,
        "%["  => "a\nb".string,
        "\""  => "a\nb".string,
        "%r[" => regex("a\\nb"),
        "/"   => regex("a\\nb"),
        "%x[" => command("a\nb"),
        "`"   => command("a\nb"),
        "%w[" => string_array("a\\nb".string),
        "%W[" => string_array("a\nb".string),
        "%i[" => symbol_array("a\\nb".symbol),
        ":\"" => "a\nb".symbol,
      }
      it_parses_literal "a\\tb", {
        "%q[" => "a\\tb".string,
        "%Q[" => "a\tb".string,
        "%["  => "a\tb".string,
        "\""  => "a\tb".string,
        "%r[" => regex("a\\tb"),
        "/"   => regex("a\\tb"),
        "%x[" => command("a\tb"),
        "`"   => command("a\tb"),
        "%w[" => string_array("a\\tb".string),
        "%W[" => string_array("a\tb".string),
        "%i[" => symbol_array("a\\tb".symbol),
        ":\"" => "a\tb".symbol,
      }
      it_parses_literal "a\\rb", {
        "%q[" => "a\\rb".string,
        "%Q[" => "a\rb".string,
        "%["  => "a\rb".string,
        "\""  => "a\rb".string,
        "%r[" => regex("a\\rb"),
        "/"   => regex("a\\rb"),
        "%x[" => command("a\rb"),
        "`"   => command("a\rb"),
        "%w[" => string_array("a\\rb".string),
        "%W[" => string_array("a\rb".string),
        "%i[" => symbol_array("a\\rb".symbol),
        ":\"" => "a\rb".symbol,
      }
      it_parses_literal "a\\\nb", {
        "%q[" => "a\\\nb".string,
        "%Q[" => "ab".string,
        "%["  => "ab".string,
        "\""  => "ab".string,
        "%r[" => regex("a\nb"),
        "/"   => regex("a\nb"),
        "%x[" => command("ab"),
        "`"   => command("ab"),
        "%w[" => string_array("a\nb".string),
        "%W[" => string_array("ab".string),
        "%i[" => symbol_array("a\nb".symbol),
        ":\"" => "a\nb".symbol,
      }
      it_parses_literal "a\\u{41}b", {
        "%q[" => "a\\u{41}b".string,
        "%Q[" => "aAb".string,
        "%["  => "aAb".string,
        "\""  => "aAb".string,
        "%r[" => regex("a\\u{41}b"),
        "/"   => regex("a\\u{41}b"),
        "`"   => command("aAb"),
        "%w[" => string_array("a\\u{41}b".string),
        "%W[" => string_array("aAb".string),
        "%i[" => symbol_array("a\\u{41}b".symbol),
        ":\"" => "aAb".symbol,
      }
      it_parses_literal "a\\x41b", {
        "%q[" => "a\\x41b".string,
        "%Q[" => "aAb".string,
        "%["  => "aAb".string,
        "\""  => "aAb".string,
        "%r[" => regex("a\\x41b"),
        "/"   => regex("a\\x41b"),
        "%x[" => command("aAb"),
        "`"   => command("aAb"),
        "%w[" => string_array("a\\x41b".string),
        "%W[" => string_array("aAb".string),
        "%i[" => symbol_array("a\\x41b".symbol),
        ":\"" => "aAb".symbol,
      }
      it_parses_literal "a\\101b", {
        "%q[" => "a\\101b".string,
        "%Q[" => "aAb".string,
        "%["  => "aAb".string,
        "\""  => "aAb".string,
        "%r[" => regex("a\\101b"),
        "/"   => regex("a\\101b"),
        "%x[" => command("aAb"),
        "`"   => command("aAb"),
        "%w[" => string_array("a\\101b".string),
        "%W[" => string_array("aAb".string),
        "%i[" => symbol_array("a\\101b".symbol),
        ":\"" => "aAb".symbol,
      }
      it_parses_literal "a\#{x}b", {
        "%q[" => "a\#{x}b".string,
        "%Q[" => StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode),
        "%["  => StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode),
        "\""  => StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode),
        "%r[" => regex(StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode)),
        "/"   => regex(StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode)),
        "%x[" => command(StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode)),
        "`"   => command(StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode)),
        "%w[" => string_array("a\#{x}b".string),
        "%W[" => string_array(StringInterpolation.new(["a".string, Call.new("x"), "b".string] of ASTNode)),
        "%i[" => symbol_array("a\#{x}b".symbol),
        ":\"" => "a\#{x}b".symbol,
      }
      it_parses_literal "a\\\#{x}b", {
        "%q[" => "a\\\#{x}b".string,
        "%Q[" => "a\#{x}b".string,
        "%["  => "a\#{x}b".string,
        "\""  => "a\#{x}b".string,
        "%r[" => regex("a\\\#{x}b"),
        "/"   => regex("a\\\#{x}b"),
        "%x[" => command("a\#{x}b"),
        "`"   => command("a\#{x}b"),
        "%w[" => string_array("a\\\#{x}b".string),
        "%W[" => string_array("a\#{x}b".string),
        "%i[" => symbol_array("a\\\#{x}b".symbol),
        ":\"" => "a\#{x}b".symbol,
      }
      it_parses_literal "a\\]b", {
        "%q[" => %(unexpected token: "b"), # ref #5403
        "%q{" => "a\\]b".string,
        "%q|" => "a\\]b".string,
        "%Q[" => "a]b".string,
        "%["  => "a]b".string,
        "\""  => "a]b".string,
        "%r[" => regex("a\\]b"),
        "/"   => regex("a\\]b"),
        "%x[" => command("a]b"),
        "`"   => command("a]b"),
        "%w[" => string_array("a]b".string),
        "%w{" => string_array("a\\]b".string),
        "%w|" => string_array("a\\]b".string),
        "%W[" => string_array("a]b".string),
        "%i[" => symbol_array("a]b".symbol),
        "%i{" => symbol_array("a\\]b".symbol),
        "%i|" => symbol_array("a\\]b".symbol),
        ":\"" => "a]b".symbol,
      }
      it_parses_literal "a\\[b", {
        "%q[" => "Unterminated string literal", # ref #5403
        "%q{" => "a\\[b".string,
        "%q|" => "a\\[b".string,
        "%Q[" => "a[b".string,
        "%["  => "a[b".string,
        "\""  => "a[b".string,
        "%r[" => regex("a\\[b"),
        "/"   => regex("a\\[b"),
        "%x[" => command("a[b"),
        "`"   => command("a[b"),
        "%w[" => string_array("a[b".string),
        "%w{" => string_array("a\\[b".string),
        "%w|" => string_array("a\\[b".string),
        "%W[" => string_array("a[b".string),
        "%i[" => symbol_array("a[b".symbol),
        "%i{" => symbol_array("a\\[b".symbol),
        "%i|" => symbol_array("a\\[b".symbol),
        ":\"" => "a[b".symbol,
      }
      it_parses_literal "a\\[b\\]c", {
        "%q[" => "a\\[b\\]c".string,
        "%Q[" => "a[b]c".string,
        "%["  => "a[b]c".string,
        "\""  => "a[b]c".string,
        "%r[" => regex("a\\[b\\]c"),
        "/"   => regex("a\\[b\\]c"),
        "%x[" => command("a[b]c"),
        "`"   => command("a[b]c"),
        "%w[" => string_array("a[b]c".string),
        "%w{" => string_array("a\\[b\\]c".string),
        "%w|" => string_array("a\\[b\\]c".string),
        "%W[" => string_array("a[b]c".string),
        "%i[" => symbol_array("a[b]c".symbol),
        "%i{" => symbol_array("a\\[b\\]c".symbol),
        "%i|" => symbol_array("a\\[b\\]c".symbol),
        ":\"" => "a[b]c".symbol,
      }
      it_parses_literal "a[b\\]c", {
        "%q[" => "a[b\\]c".string,
        "%Q[" => "Unterminated string literal", # ref #5403
        "%Q{" => "a[b]c".string,
        "%Q|" => "a[b]c".string,
        "%["  => "Unterminated string literal", # ref #5403
        "%{"  => "a[b]c".string,
        "%|"  => "a[b]c".string,
        "\""  => "a[b]c".string,
        "%r[" => "Unterminated regular expression", # ref #5403
        "%r{" => regex("a[b\\]c"),                  # iyi: no parse-time pattern check, so the unterminated class is the engine's to refuse (SPEC.md III.10)
        "%r|" => regex("a[b\\]c"),                  # iyi: no parse-time pattern check, so the unterminated class is the engine's to refuse (SPEC.md III.10)
        "/"   => regex("a[b\\]c"),                  # iyi: no parse-time pattern check, so the unterminated class is the engine's to refuse (SPEC.md III.10)
        "%x[" => "Unterminated command literal",    # ref #5403
        "%x{" => command("a[b]c".string),
        "%x|" => command("a[b]c".string),
        "`"   => command("a[b]c"),
        "%w[" => "Unterminated string array literal", # ref #5403
        "%w{" => string_array("a[b\\]c".string),
        "%w|" => string_array("a[b\\]c".string),
        "%W[" => "Unterminated string array literal", # ref #5403
        "%W{" => string_array("a[b]c".string),
        "%W|" => string_array("a[b]c".string),
        "%i[" => "Unterminated symbol array literal", # ref #5403
        "%i{" => symbol_array("a[b\\]c".symbol),
        "%i|" => symbol_array("a[b\\]c".symbol),
        ":\"" => "a[b]c".symbol,
      }
      it_parses_literal "a\\\\ b", {
        "%q[" => "a\\\\ b".string,
        "%Q[" => "a\\ b".string,
        "%["  => "a\\ b".string,
        "\""  => "a\\ b".string,
        "%r[" => regex("a\\\\ b"),
        "/"   => regex("a\\\\ b"),
        "%x[" => command("a\\ b"),
        "`"   => command("a\\ b"),
        "%w[" => string_array("a\\".string, "b".string),
        "%W[" => string_array("a\\".string, "b".string),
        "%i[" => symbol_array("a\\".symbol, "b".symbol),
        ":\"" => "a\\ b".symbol,
      }
      it_parses_literal "\\\\a", {
        "%q[" => "\\\\a".string,
        "%Q[" => "\\a".string,
        "%["  => "\\a".string,
        "\""  => "\\a".string,
        "%r[" => regex("\\\\a"),
        "/"   => regex("\\\\a"),
        "%x[" => command("\\a"),
        "`"   => command("\\a"),
        "%w[" => string_array("\\a".string),
        "%W[" => string_array("\\a".string),
        "%i[" => symbol_array("\\a".symbol),
        ":\"" => "\\a".symbol,
      }
      it_parses_literal "\\", {
        "%q[" => "\\".string,
        "%Q[" => "Unterminated string literal",
        "%["  => "Unterminated string literal",
        "\""  => "Unterminated string literal",
        "%r[" => "Unterminated regular expression",
        "/"   => "Unterminated regular expression",
        "%x[" => "Unterminated command literal",
        "`"   => "Unterminated command literal",
        "%w[" => "Unterminated string array literal",
        "%W[" => "Unterminated string array literal",
        "%i[" => "Unterminated symbol array literal",
        ":\"" => "unterminated quoted symbol",
      }
      it_parses_literal "\\\\", {
        "%q[" => "\\\\".string,
        "%Q[" => "\\".string,
        "%["  => "\\".string,
        "\""  => "\\".string,
        "%r[" => regex("\\\\"),
        "/"   => regex("\\\\"),
        "%x[" => command("\\"),
        "`"   => command("\\"),
        "%w[" => string_array("\\".string),
        "%W[" => string_array("\\".string),
        "%i[" => symbol_array("\\".symbol),
        ":\"" => "\\".symbol,
      }
      it_parses_literal "\\\\\\", {
        "%q[" => "\\\\\\".string,
        "%Q[" => "Unterminated string literal",
        "%["  => "Unterminated string literal",
        "\""  => "Unterminated string literal",
        "%r[" => "Unterminated regular expression",
        "/"   => "Unterminated regular expression",
        "%x[" => "Unterminated command literal",
        "`"   => "Unterminated command literal",
        "%w[" => "Unterminated string array literal",
        "%W[" => "Unterminated string array literal",
        "%i[" => "Unterminated symbol array literal",
        ":\"" => "unterminated quoted symbol",
      }
    end

    it_parses "%W[ foo]", (["foo".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[foo ]", (["foo".string] of ASTNode).array_of(Path.global("String"))
    it_parses %q(%W[ #{1}]), ([StringInterpolation.new([1.int32] of ASTNode)] of ASTNode).array_of(Path.global("String"))
    it_parses %q(%W[#{1} ]), ([StringInterpolation.new([1.int32] of ASTNode)] of ASTNode).array_of(Path.global("String"))

    it_parses %(%W{hello \\n world}), (["hello".string, "\n".string, "world".string] of ASTNode).array_of(Path.global("String"))
    it_parses %(%w{hello \\n world}), (["hello".string, "\\n".string, "world".string] of ASTNode).array_of(Path.global("String"))

    it_parses "%W[a\nb]", (["a".string, "b".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\tb]", (["a".string, "b".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\r\nb]", (["a".string, "b".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\nb]", (["a\nb".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\tb]", (["a\tb".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\rb]", (["a\rb".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\\nb]", (["ab".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\\n b]", (["ab".string] of ASTNode).array_of(Path.global("String"))
    it_parses "%W[a\\u{61}b]", (["aab".string] of ASTNode).array_of(Path.global("String"))

    describe "string array" do
      describe "parses %W interpolation into StringInterpolation" do
        it_parses %q[%W(one #{two} three)], ([
          "one".string,
          StringInterpolation.new([Call.new(nil, "two")] of ASTNode),
          "three".string,
        ] of ASTNode).array_of(Path.global("String"))
      end

      describe "parses %w without interpolation (keeps literal)" do
        it_parses %q[%w(one #{two} three)], ([
          "one".string,
          %q(#{two}).string,
          "three".string,
        ] of ASTNode).array_of(Path.global("String"))
      end

      describe "parses %W with escaped interpolation (keeps literal)" do
        it_parses %q[%W(one \#{two} three)], ([
          "one".string,
          %q(#{two}).string,
          "three".string,
        ] of ASTNode).array_of(Path.global("String"))
      end

      describe "collapses interpolation of string literal in %W" do
        it_parses %q[%W(one #{"two three"} four)], ([
          "one".string, "two three".string,
          "four".string,
        ] of ASTNode).array_of(Path.global("String"))
      end

      describe "keeps StringInterpolation for non-string expressions" do
        it_parses %q[%W(one #{two.bar} three)], ([
          "one".string,
          StringInterpolation.new([Call.new(Call.new(nil, "two"), "bar")] of ASTNode),
          "three".string,
        ] of ASTNode).array_of(Path.global("String"))
      end

      describe "raises on unterminated interpolation in %W" do
        assert_syntax_error(%q[%W(one #{two)], "Unterminated string interpolation")
      end

      describe "splat" do
        it_parses %q(%W[#{*%w(one two)}]), ([Splat.new((["one".string, "two".string] of ASTNode).array_of(Path.global("String")))] of ASTNode).array_of(Path.global("String"))
        it_parses %q(%W[#{*a}]), ([Splat.new(Call.new(nil, "a"))] of ASTNode).array_of(Path.global("String"))

        assert_syntax_error(%q(%W[a#{*b}]), "splat interpolation must be the only piece in a string array element")
        assert_syntax_error(%q(%W[#{a}#{*b}]), "splat interpolation must be the only piece in a string array element")
        assert_syntax_error(%q(%W[#{*a}b]), "splat interpolation must be the only piece in a string array element")
        assert_syntax_error(%q(%W[#{*a}#{b}]), "splat interpolation must be the only piece in a string array element")
      end
    end

    assert_syntax_error "%w(", "Unterminated string array literal"
    assert_syntax_error "%w{one}}", "expecting token 'EOF', not '}'"
    assert_syntax_error "%w{{one}", "Unterminated string array literal"
    assert_syntax_error "%W(", "Unterminated string array literal"
    assert_syntax_error "%W{one}}", "expecting token 'EOF', not '}'"
    assert_syntax_error "%W{{one}", "Unterminated string array literal"
    assert_syntax_error "%i(", "Unterminated symbol array literal"
    assert_syntax_error "%i{one}}", "expecting token 'EOF', not '}'"
    assert_syntax_error "%i{{one}", "Unterminated symbol array literal"
    assert_syntax_error "%x(", "Unterminated command literal"
    assert_syntax_error "%r(", "Unterminated regular expression"
    assert_syntax_error "%q(", "Unterminated string literal"
    assert_syntax_error "%Q(", "Unterminated string literal"
    assert_syntax_error "<<-HEREDOC", "Unexpected EOF on heredoc identifier"
    assert_syntax_error "<<-HEREDOC\n", "Unterminated heredoc"
    assert_syntax_error "<<-'HEREDOC'", "Unexpected EOF on heredoc identifier"
    assert_syntax_error "<<-'HEREDOC'\n", "Unterminated heredoc"

    assert_syntax_error "[1\n,2]", "expecting token ']', not ','"
    assert_syntax_error "{1\n,2}", "expecting token '}', not ','"
    assert_syntax_error "{1, 2\n,3}", "expecting token '}', not ','"
    assert_syntax_error "{1 => 2\n,3 => 4}", "expecting token '}', not ','"
    assert_syntax_error "foo(1\n,2)", "expecting token ')', not ','"
    assert_syntax_error "foo(a: 1\n,b: 2)", "expecting token ')', not ','"
    assert_syntax_error "def foo(x\n,y); 1; end", "expecting token ')', not ','"
    assert_syntax_error "macro foo(x\n,y); 1; end", "expecting token ')', not ','"
    assert_syntax_error "class Foo(X\n,Y); 1; end", "expecting token ')', not ','"
    assert_syntax_error "Foo(X\n,Y)", "expecting token ')', not ','"
    assert_syntax_error "Foo(x: X\n,y: Y)", "expecting token ')', not ','"

    it_parses "annotation Foo; end", AnnotationDef.new("Foo".path)
    it_parses "annotation Foo\n\nend", AnnotationDef.new("Foo".path)
    it_parses "annotation Foo::Bar\n\nend", AnnotationDef.new(Path.new("Foo", "Bar"))

    it_parses %(annotation Foo\nend\nrequire "bar"), [AnnotationDef.new("Foo".path), Require.new("bar")]

    assert_syntax_error "def foo(x : *Int32); end", "invalid type splat"
    assert_syntax_error "def foo(x : (*Int32)); end", "invalid type splat"
    assert_syntax_error "def foo(x : Int32, Int32); end"
    assert_syntax_error "def foo(x : (Int32, Int32)); end"
    assert_syntax_error "def foo(x : (Int32, Int32) | Int32); end"
    assert_syntax_error "def foo(x : Int32 | (Int32, Int32)); end"
    assert_syntax_error "def foo(x : {Int32, (Int32, Int32)}); end"
    assert_syntax_error "def foo(x : 1); end"
    assert_syntax_error "def foo(x : {sizeof(Int32), 2}); end"
    assert_syntax_error "def foo(x : Array({sizeof(Int32), 2})); end"

    it "gets corrects of ~" do
      node = Parser.parse("\n  ~1")
      loc = node.location.should_not be_nil
      loc.line_number.should eq(2)
      loc.column_number.should eq(3)
    end

    it "gets corrects end location for var" do
      parser = Parser.new("foo = 1\nfoo; 1")
      node = parser.parse.as(Expressions).expressions[1]
      end_loc = node.end_location.should_not be_nil
      end_loc.line_number.should eq(2)
      end_loc.column_number.should eq(3)
    end

    it "gets corrects end location for var + var" do
      parser = Parser.new("foo = 1\nfoo + nfoo; 1")
      node = parser.parse.as(Expressions).expressions[1].as(Call).obj.as(Var)
      end_loc = node.end_location.should_not be_nil
      end_loc.line_number.should eq(2)
      end_loc.column_number.should eq(3)
    end

    it "gets corrects end location for block with { ... }" do
      parser = Parser.new("foo { 1 + 2 }; 1")
      node = parser.parse.as(Expressions).expressions[0].as(Call)
      block = node.block.should_not be_nil
      end_loc = block.end_location.should_not be_nil
      end_loc.line_number.should eq(1)
      end_loc.column_number.should eq(13)
      node.end_location.should eq(end_loc)
    end

    it "gets corrects end location for block with do ... end" do
      parser = Parser.new("foo do\n  1 + 2\nend; 1")
      node = parser.parse.as(Expressions).expressions[0].as(Call)
      block = node.block.should_not be_nil
      end_loc = block.end_location.should_not be_nil
      end_loc.line_number.should eq(3)
      end_loc.column_number.should eq(3)
      node.end_location.should eq(end_loc)
    end

    it "gets correct location after macro with yield" do
      parser = Parser.new(<<-CODE)
        macro foo
          yield
        end

        1 + 'a'
        CODE
      node = parser.parse.as(Expressions).expressions[1]
      loc = node.location.should_not be_nil
      loc.line_number.should eq(5)
    end

    it "gets correct location with \r\n (#1558)" do
      nodes = Parser.parse("class Foo\r\nend\r\n\r\n1").as(Expressions)
      loc = nodes.last.location.should_not be_nil
      loc.line_number.should eq(4)
      loc.column_number.should eq(1)
    end

    it "sets location of enum method" do
      parser = Parser.new("enum Foo; A; def bar; end; end")
      node = parser.parse.as(EnumDef).members[1].as(Def)
      loc = node.location.should_not be_nil
      loc.line_number.should eq(1)
      loc.column_number.should eq(14)
    end

    it "gets correct location after macro with yield" do
      parser = Parser.new(%(\n  1 ? 2 : 3))
      node = parser.parse
      loc = node.location.should_not be_nil
      loc.line_number.should eq(2)
      loc.column_number.should eq(3)
    end

    it "gets correct location of empty exception handler inside def" do
      parser = Parser.new("def foo\nensure\nend")
      node = parser.parse.as(Def).body
      loc = node.location.should_not be_nil
      loc.line_number.should eq(2)
    end

    it "sets location of +=" do
      parser = Parser.new("a = 1; a += 2")
      node = parser.parse.as(Expressions).expressions[1]

      node.name_location.should_not be_nil
      name_location = node.name_location.should_not be_nil

      name_location.line_number.should eq(1)
      name_location.column_number.should eq(10)
    end

    it "sets location of obj.x += as call" do
      parser = Parser.new("a = 1; a.x += 2")
      node = parser.parse.as(Expressions).expressions[1]

      node.name_location.should_not be_nil
      name_location = node.name_location.should_not be_nil

      name_location.line_number.should eq(1)
      name_location.column_number.should eq(12)
    end

    it "sets location of top-level fun name" do
      parser = Parser.new("fun foo; end")
      node = parser.parse.as(FunDef)

      name_location = node.name_location.should_not be_nil
      name_location.line_number.should eq(1)
      name_location.column_number.should eq(5)
    end

    it "sets location of lib fun name" do
      parser = Parser.new("lib Foo; fun foo; end")
      node = parser.parse.as(LibDef).body.as(FunDef)

      name_location = node.name_location.should_not be_nil
      name_location.line_number.should eq(1)
      name_location.column_number.should eq(14)
    end

    it "sets correct location of proc literal" do
      parser = Parser.new("->(\n  x : Int32,\n  y : String\n) { }")
      node = parser.parse.as(ProcLiteral)
      loc = node.location.should_not be_nil
      loc.line_number.should eq(1)
      loc.column_number.should eq(1)
    end

    it "sets correct location of `else` of if statement" do
      parser = Parser.new("if foo\nelse\nend")
      node = parser.parse.as(If)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.else_location.should_not(be_nil).line_number.should eq(2)
      node.end_location.should_not(be_nil).line_number.should eq(3)

      parser = Parser.new("if foo\nend")
      node = parser.parse.as(If)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.else_location.should be_nil
      node.end_location.should_not(be_nil).line_number.should eq(2)
    end

    it "sets correct location of `elsif` of if statement" do
      parser = Parser.new("if foo\nelsif bar\nend")
      node = parser.parse.as(If)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.else_location.should_not(be_nil).line_number.should eq(2)
      node.end_location.should_not(be_nil).line_number.should eq(3)
    end

    it "sets correct location of `else` of unless statement" do
      parser = Parser.new("unless foo\nelse\nend")
      node = parser.parse.as(Unless)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.else_location.should_not(be_nil).line_number.should eq(2)
      node.end_location.should_not(be_nil).line_number.should eq(3)
    end

    it "sets correct location and end location of `begin` block" do
      parser = Parser.new("begin\nfoo\nend")
      node = parser.parse.as(Expressions)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.end_location.should_not(be_nil).line_number.should eq(3)
    end

    it "sets correct location and end location of parenthesized empty block" do
      parser = Parser.new("()")
      node = parser.parse.as(Expressions)
      node.location.should_not(be_nil).column_number.should eq(1)
      node.end_location.should_not(be_nil).column_number.should eq(2)
    end

    it "sets correct location and end location of parenthesized block" do
      parser = Parser.new("(foo; bar)")
      node = parser.parse.as(Expressions)
      node.location.should_not(be_nil).column_number.should eq(1)
      node.end_location.should_not(be_nil).column_number.should eq(10)
    end

    it "sets correct locations of keywords of exception handler" do
      parser = Parser.new("begin\nrescue\nelse\nensure\nend")
      node = parser.parse.as(ExceptionHandler)
      node.location.should_not(be_nil).line_number.should eq(1)
      node.rescues.should_not(be_nil).first.location.should_not(be_nil).line_number.should eq(2)
      node.else_location.should_not(be_nil).line_number.should eq(3)
      node.ensure_location.should_not(be_nil).line_number.should eq(4)
      node.end_location.should_not(be_nil).line_number.should eq(5)
    end

    it "sets correct locations of macro if / else" do
      parser = Parser.new(<<-CODE)
        {% if 1 == val %}
          "one!"
          "bar"
        {% else %}
          "not one"
          "bar"
        {% end %}
        CODE

      node = parser.parse.as MacroIf

      location = node.cond.location.should_not be_nil
      location.line_number.should eq 1
      location = node.cond.end_location.should_not be_nil
      location.line_number.should eq 1

      location = node.then.location.should_not be_nil
      location.line_number.should eq 1
      location = node.then.end_location.should_not be_nil
      location.line_number.should eq 4

      location = node.else.location.should_not be_nil
      location.line_number.should eq 4
      location = node.else.end_location.should_not be_nil
      location.line_number.should eq 7
    end

    it "sets correct locations of macro if / elsif" do
      parser = Parser.new(<<-CODE)
        {% if 1 == val %}
          "one!"
          "bar"
        {% elsif 2 == val %}
          "not one"
          "bar"
        {% end %}
        CODE

      node = parser.parse.as MacroIf

      location = node.cond.location.should_not be_nil
      location.line_number.should eq 1
      location = node.cond.end_location.should_not be_nil
      location.line_number.should eq 1

      location = node.then.location.should_not be_nil
      location.line_number.should eq 1
      location = node.then.end_location.should_not be_nil
      location.line_number.should eq 4

      location = node.else.location.should_not be_nil
      location.line_number.should eq 4
      location = node.else.end_location.should_not be_nil
      location.line_number.should eq 7
    end

    it "sets correct locations of macro if / else / elsif" do
      parser = Parser.new(<<-CODE)
        {% if 1 == val %}
          "one!"
          "bar"
        {% elsif 2 == val %}
          "not one"
          "bar"
        {% else %}
          "biz"
          "blah"
        {% end %}
        CODE

      node = parser.parse.as MacroIf

      location = node.cond.location.should_not be_nil
      location.line_number.should eq 1
      location = node.cond.end_location.should_not be_nil
      location.line_number.should eq 1

      location = node.then.location.should_not be_nil
      location.line_number.should eq 1
      location = node.then.end_location.should_not be_nil
      location.line_number.should eq 4

      location = node.else.location.should_not be_nil
      location.line_number.should eq 4
      location = node.else.end_location.should_not be_nil
      location.line_number.should eq 10
    end

    it "sets the correct location for MacroExpressions in a MacroIf" do
      parser = Parser.new(<<-CODE)
        {% if 1 == 2 %}
          {{2 * 2}}
        {% else %}
           {%
             1 + 1
             2 + 2
           %}
        {% end %}
        CODE

      node = parser.parse.should be_a MacroIf
      location = node.location.should_not be_nil
      location.line_number.should eq 1
      location.column_number.should eq 1

      then_node = node.then.should be_a Expressions
      then_node_location = then_node.location.should_not be_nil
      then_node_location.line_number.should eq 1
      then_node_location = then_node.end_location.should_not be_nil
      then_node_location.line_number.should eq 3

      then_node_location = then_node.expressions[1].location.should_not be_nil
      then_node_location.line_number.should eq 2
      then_node_location.column_number.should eq 3
      then_node_location = then_node.expressions[1].end_location.should_not be_nil
      then_node_location.line_number.should eq 2
      then_node_location.column_number.should eq 11

      else_node = node.else.should be_a Expressions
      else_node_location = else_node.location.should_not be_nil
      else_node_location.line_number.should eq 3
      else_node_location = else_node.end_location.should_not be_nil
      else_node_location.line_number.should eq 8

      else_node = node.else.should be_a Expressions
      else_node_location = else_node.expressions[1].location.should_not be_nil
      else_node_location.line_number.should eq 4
      else_node_location = else_node.expressions[1].end_location.should_not be_nil
      else_node_location.line_number.should eq 7
    end

    it "sets correct location of Begin within another node" do
      parser = Parser.new(<<-CODE)
        macro finished
          {% begin %}
            {{2 * 2}}
             {%
               1 + 1
               2 + 2
             %}
          {% end %}
        end
        CODE

      node = parser.parse.should be_a Macro
      node = node.body.should be_a Expressions
      node = node.expressions[1].should be_a MacroIf

      location = node.location.should_not be_nil
      location.line_number.should eq 2
      location = node.end_location.should_not be_nil
      location.line_number.should eq 8
    end

    it "sets correct location of MacroIf within another node" do
      parser = Parser.new(<<-CODE)
        macro finished
          {% if false %}
            {{2 * 2}}
             {%
               1 + 1
               2 + 2
             %}
          {% end %}
        end
        CODE

      node = parser.parse.should be_a Macro
      node = node.body.should be_a Expressions
      node = node.expressions[1].should be_a MacroIf

      location = node.location.should_not be_nil
      location.line_number.should eq 2
      location = node.end_location.should_not be_nil
      location.line_number.should eq 8
    end

    it "sets correct location of MacroIf (unless) within another node" do
      parser = Parser.new(<<-CODE)
        macro finished
          {% unless false %}
            {{2 * 2}}
             {%
               1 + 1
               2 + 2
             %}
          {% end %}
        end
        CODE

      node = parser.parse.should be_a Macro
      node = node.body.should be_a Expressions
      node = node.expressions[1].should be_a MacroIf

      location = node.location.should_not be_nil
      location.line_number.should eq 2
      location = node.end_location.should_not be_nil
      location.line_number.should eq 8
    end

    it "sets correct location for output macro expression in for loop" do
      parser = Parser.new(<<-CODE)
        {% for foo in bar %}
          {{ if true
                foo
                bar
              end }}
        {% end %}
        CODE

      node = parser.parse.should be_a MacroFor
      node = node.body.should be_a Expressions

      node = node.expressions[1].should be_a MacroExpression

      location = node.location.should_not be_nil
      location.line_number.should eq 2
      location = node.end_location.should_not be_nil
      location.line_number.should eq 5

      node = node.exp.should be_a If

      location = node.location.should_not be_nil
      location.line_number.should eq 2
      location = node.end_location.should_not be_nil
      location.line_number.should eq 5
    end

    it "sets correct location for single node within another node" do
      parser = Parser.new(<<-CODE)
        macro finished
          {% verbatim do %}
            {%

              a = 1 %}
          {% end %}
        end
        CODE

      node = parser.parse.should be_a Macro
      node = node.body.should be_a Expressions
      node = node.expressions[1].should be_a MacroVerbatim
      node = node.exp.should be_a Expressions
      node = node.expressions[1].should be_a MacroExpression

      location = node.location.should_not be_nil
      location.line_number.should eq 3
      location = node.end_location.should_not be_nil
      location.line_number.should eq 5

      assign = node.exp.should be_a Assign

      location = assign.location.should_not be_nil
      location.line_number.should eq 5
      location = assign.end_location.should_not be_nil
      location.line_number.should eq 5

      target = assign.target.should be_a Var

      location = target.location.should_not be_nil
      location.line_number.should eq 5
      location = target.end_location.should_not be_nil
      location.line_number.should eq 5

      value = assign.value.should be_a NumberLiteral

      location = value.location.should_not be_nil
      location.line_number.should eq 5
      location = value.end_location.should_not be_nil
      location.line_number.should eq 5
    end

    it "sets correct location for multiple nodes within another node" do
      parser = Parser.new(<<-CODE)
        macro finished
          {% verbatim do %}
            {%


              a = 1
              b = 2 %}
          {% end %}
        end
        CODE

      node = parser.parse.should be_a Macro
      node = node.body.should be_a Expressions
      node = node.expressions[1].should be_a MacroVerbatim
      node = node.exp.should be_a Expressions
      node = node.expressions[1].should be_a MacroExpression

      location = node.location.should_not be_nil
      location.line_number.should eq 3
      location = node.end_location.should_not be_nil
      location.line_number.should eq 7

      node = node.exp.should be_a Expressions
      assign = node.expressions[0].should be_a Assign

      location = assign.location.should_not be_nil
      location.line_number.should eq 6
      location = assign.end_location.should_not be_nil
      location.line_number.should eq 6

      target = assign.target.should be_a Var

      location = target.location.should_not be_nil
      location.line_number.should eq 6
      location = target.end_location.should_not be_nil
      location.line_number.should eq 6

      value = assign.value.should be_a NumberLiteral

      location = value.location.should_not be_nil
      location.line_number.should eq 6
      location = value.end_location.should_not be_nil
      location.line_number.should eq 6

      assign = node.expressions[1].should be_a Assign

      location = assign.location.should_not be_nil
      location.line_number.should eq 7
      location = assign.end_location.should_not be_nil
      location.line_number.should eq 7

      target = assign.target.should be_a Var

      location = target.location.should_not be_nil
      location.line_number.should eq 7
      location = target.end_location.should_not be_nil
      location.line_number.should eq 7

      value = assign.value.should be_a NumberLiteral

      location = value.location.should_not be_nil
      location.line_number.should eq 7
      location = value.end_location.should_not be_nil
      location.line_number.should eq 7
    end

    it "sets correct locations of MacroVar in MacroIf / else" do
      parser = Parser.new(<<-CODE)
        {% if true %}
          %a = {{ 1 + 1 }}
        {% else %}
          %b = {{ 2 + 2 }}
        {% end %}
        CODE

      node = parser.parse.should be_a MacroIf

      assert_location node.cond, 1, 1

      then_node = node.then.should be_a Expressions
      then_node = then_node.expressions[1].should be_a MacroVar
      assert_location then_node, 2, 2

      else_node = node.else.should be_a Expressions
      else_node = else_node.expressions[1].should be_a MacroVar
      assert_location else_node, 4, 4
    end

    it "sets correct location of trailing ensure" do
      parser = Parser.new("foo ensure bar")
      node = parser.parse.as(ExceptionHandler)
      ensure_location = node.ensure_location.should_not(be_nil)
      ensure_location.line_number.should eq(1)
      ensure_location.column_number.should eq(5)
    end

    it "sets correct location of trailing rescue" do
      source = "foo rescue bar"
      parser = Parser.new(source)
      node = parser.parse.as(ExceptionHandler).rescues.should_not(be_nil)[0]
      node_source(source, node).should eq("rescue bar")
    end

    it "sets correct location of call name" do
      source = "foo(bar)"
      node = Parser.new(source).parse.as(Call)
      source_between(source, node.name_location, node.name_end_location).should eq("foo")
    end

    it "sets correct location of call name in operator assignment" do
      source = "@foo.bar += 1"
      node = Parser.parse(source).as(OpAssign).target.as(Call)
      source_between(source, node.name_location, node.name_end_location).should eq("bar")
    end

    it "sets correct location of element in array literal" do
      source = "%i(foo bar)"
      elements = Parser.new(source).parse.as(ArrayLiteral).elements
      node_source(source, elements[0]).should eq("foo")
      node_source(source, elements[1]).should eq("bar")
    end

    it "sets correct location of implicit tuple literal of multi-return" do
      source = "def foo; return 1, 2; end"
      node = Parser.new(source).parse.as(Def).body.as(Return).exp.should_not be_nil
      node_source(source, node).should eq("1, 2")
    end

    it "sets correct location of var in type declaration" do
      source = "foo : Int32"
      node = Parser.new(source).parse.as(TypeDeclaration).var
      node_source(source, node).should eq("foo")

      source = "begin : Int32"
      node = Parser.new(source).parse.as(TypeDeclaration).var
      node_source(source, node).should eq("begin")
    end

    it "sets correct location of var in proc pointer" do
      source = "foo : Foo; ->foo.bar"
      expressions = Parser.new(source).parse.as(Expressions).expressions
      node = expressions[1].as(ProcPointer).obj.should_not be_nil
      node_source(source, node).should eq("foo")
    end

    it "sets correct location of var in macro for loop" do
      source = "{% for foo, bar in baz %} {% end %}"
      node = Parser.new(source).parse.as(MacroFor)
      node_source(source, node.vars[0]).should eq("foo")
      node_source(source, node.vars[1]).should eq("bar")
    end

    it "sets correct location of receiver var in method def" do
      source = "def foo.bar; end"
      node = Parser.new(source).parse.as(Def).receiver.should_not be_nil
      node_source(source, node).should eq("foo")
    end

    it "sets correct location of vars in C struct" do
      source = "lib Foo; struct Bar; fizz, buzz : Int32; end; end"
      expressions = Parser.new(source).parse.as(LibDef).body.as(CStructOrUnionDef).body.as(Expressions).expressions
      node_source(source, expressions[0].as(TypeDeclaration).var).should eq("fizz")
      node_source(source, expressions[1].as(TypeDeclaration).var).should eq("buzz")
    end

    it "sets correct location of a parenthesized union" do
      source = "foo : (String | Nil) | Foo"
      node = Parser.new(source).parse.as(TypeDeclaration)

      union = node.declared_type.should be_a Union
      node_source(source, union)
        .should eq("(String | Nil) | Foo")

      inner_union = union.types.first.should be_a Union
      node_source(source, inner_union)
        .should eq("(String | Nil)")
    end

    it "doesn't override yield with macro yield" do
      parser = Parser.new("def foo; yield 1; {% begin %} yield 1 {% end %}; end")
      a_def = parser.parse.as(Def)
      a_def.block_arity.should eq(1)
    end

    it "correctly computes line number after `\\{%\n` (#9857)" do
      code = <<-CODE
      macro foo
        \\{%
          1
        %}
      end

      1
      CODE

      exps = Parser.parse(code).as(Expressions)
      exps.expressions[1].location.should_not(be_nil).line_number.should eq(7)
    end

    it "sets correct location for fun def" do
      source = "lib LibFoo; fun foo(x : Int32); end"
      node = Parser.new(source).parse.as(LibDef).body

      node_source(source, node).should eq("fun foo(x : Int32)")
    end

    it "sets correct location for fun def with return type" do
      source = "lib LibFoo; fun foo(x : Int32) : Void; end"
      node = Parser.new(source).parse.as(LibDef).body

      node_source(source, node).should eq("fun foo(x : Int32) : Void")
    end

    it "sets correct location for fun def on multiple lines" do
      source = "lib LibFoo\nfun foo(\n    x : Int32\n  )\nend"
      node = Parser.new(source).parse.as(LibDef).body

      node_source(source, node).should eq("fun foo(\n    x : Int32\n  )")
    end

    it "sets correct location for fun def with body" do
      source = "fun foo(x : Int32) : Void\nend"
      node = Parser.new(source).parse.as(FunDef)

      node_source(source, node).should eq("fun foo(x : Int32) : Void\nend")
    end

    it "sets correct location of parameter in proc literal" do
      source = "->(foo : Bar, baz) { }"
      args = Parser.parse(source).as(ProcLiteral).def.args
      node_source(source, args[0]).should eq("foo : Bar")
      node_source(source, args[1]).should eq("baz")
    end

    it "sets correct location of splat in multiple assignment" do
      source = "*foo, bar = 1, 2"
      node = Parser.parse(source).as(MultiAssign).targets[0]
      node_source(source, node).should eq("*foo")

      source = "foo, *bar = 1, 2"
      node = Parser.parse(source).as(MultiAssign).targets[1]
      node_source(source, node).should eq("*bar")
    end

    it "sets correct location of tuple type" do
      source = "x : {Foo, Bar}"
      node = Parser.parse(source).as(TypeDeclaration).declared_type
      node_source(source, node).should eq("{Foo, Bar}")
    end

    it "sets correct location of named tuple type" do
      source = "x : {foo: Bar}"
      node = Parser.parse(source).as(TypeDeclaration).declared_type
      node_source(source, node).should eq("{foo: Bar}")
    end

    it "sets correct location of argument in named tuple type" do
      source = "x : {foo: Bar}"
      node = Parser.parse(source).as(TypeDeclaration).declared_type.as(Generic).named_args.should_not(be_nil).first
      node_source(source, node).should eq("foo: Bar")
    end

    it "sets correct location of instance variable in proc pointer" do
      source = "->@foo.x"
      node = Parser.parse(source).as(ProcPointer).obj.should_not(be_nil)
      node_source(source, node).should eq("@foo")
    end

    it "sets correct location of instance variable in proc pointer" do
      source = "->@@foo.x"
      node = Parser.parse(source).as(ProcPointer).obj.should_not(be_nil)
      node_source(source, node).should eq("@@foo")
    end

    it "sets correct location of annotation on method parameter" do
      source = "def x(@[Foo] y) end"
      node = Parser.parse(source).as(Def).args.first.parsed_annotations.should_not(be_nil).first
      node_source(source, node).should eq("@[Foo]")
    end

    it "sets correct location of annotation in lib" do
      source = "lib X; @[Foo]; end"
      node = Parser.parse(source).as(LibDef).body
      node_source(source, node).should eq("@[Foo]")
    end

    it "sets correct location of annotation in enum" do
      source = "enum X; @[Foo]; end"
      node = Parser.parse(source).as(EnumDef).members.first
      node_source(source, node).should eq("@[Foo]")
    end

    it "sets correct location of private method in enum" do
      source = "enum X; private def foo; end; end"
      node = Parser.parse(source).as(EnumDef).members.first
      node_source(source, node).should eq("private def foo; end")
    end

    it "sets correct location of protected macro in enum" do
      source = "enum X; protected macro foo; end; end"
      node = Parser.parse(source).as(EnumDef).members.first
      node_source(source, node).should eq("protected macro foo; end")
    end

    it "sets correct location of global path in class def" do
      source = "class ::Foo; end"
      node = Parser.parse(source).as(ClassDef).name
      node_source(source, node).should eq("::Foo")
    end

    it "sets correct location of global path in annotation" do
      source = "@[::Foo]"
      node = Parser.parse(source).as(Annotation).path
      node_source(source, node).should eq("::Foo")
    end

    it "sets correct location of proc notation inputs" do
      source = "alias T = ((A), (B)) -> R"
      proc_notation = Parser.parse(source).as(Alias).value.should be_a(ProcNotation)
      inputs = proc_notation.inputs.should be_a(Array(ASTNode))
      path = inputs.first.should(be_a(Union)).types.first.should be_a(Path)
      node_source(source, path).should eq "A"
      node_source(source, inputs[1]).should eq "(B)"
    end

    it "sets correct location of proc notation inputs" do
      source = "alias T = (A) -> R"
      proc_notation = Parser.parse(source).as(Alias).value.should be_a(ProcNotation)
      inputs = proc_notation.inputs.should be_a(Array(ASTNode))
      path = inputs.first.should be_a(Path)
      node_source(source, path).should eq "A"
      node_source(source, proc_notation).should eq "(A) -> R"
    end

    it "sets args_in_brackets to false for `a.b`" do
      parser = Parser.new("a.b")
      node = parser.parse.as(Call)
      node.args_in_brackets?.should be_false
    end

    it "sets args_in_brackets to true for `a[b]`" do
      parser = Parser.new("a[b]")
      node = parser.parse.as(Call)
      node.args_in_brackets?.should be_true
    end

    describe "iyi" do
      describe "nesting" do
        # The parser and every pass after it recurse, on the compiler's
        # stack: `iyi check` died of a stack overflow on 288 unclosed
        # `f(x: `, 500 unclosed `(` and a chain of 3,750 `+`.
        it "reads `(` nested to the limit, the literal inside a level of its own" do
          source = "#{"(" * (Parser::NESTING_LIMIT - 1)}1#{")" * (Parser::NESTING_LIMIT - 1)}"
          parse(source).to_s.should eq(source)
        end

        it "refuses one level more at the innermost token, naming the limit" do
          ex = expect_raises(SyntaxException, "nesting deeper than #{Parser::NESTING_LIMIT} levels") do
            parse("#{"(" * Parser::NESTING_LIMIT}1#{")" * Parser::NESTING_LIMIT}")
          end
          {ex.line_number, ex.column_number}.should eq({1, Parser::NESTING_LIMIT + 1})
        end

        it "refuses calls left open with a sentence where an error unwinds through each" do
          expect_raises(SyntaxException, "nesting deeper than #{Parser::NESTING_LIMIT} levels") do
            parse("def f(x)\n  x\nend\nputs #{"f(x: " * 300}")
          end
        end

        it "reads a chain as deep as the tree limit" do
          parse("x#{" + x" * (Parser::DEPTH_LIMIT - 1)}").as(Call).name.should eq("+")
        end

        it "refuses a chain one link deeper at its start, naming the limit" do
          ex = expect_raises(SyntaxException, "nested deeper than #{Parser::DEPTH_LIMIT} levels") do
            parse("puts 1\nx#{" + x" * Parser::DEPTH_LIMIT}")
          end
          {ex.line_number, ex.column_number}.should eq({2, 1})
        end

        it "counts chains through the parentheses around them" do
          # Twenty levels of 60 links each: no chain is long and no `(` is
          # deep, and the tree is 1,200 deep.
          expect_raises(SyntaxException, "nested deeper than #{Parser::DEPTH_LIMIT} levels") do
            parse("#{"(" * 20}x#{"#{" + x" * 59})" * 20}")
          end
        end
      end

      it "scopes a module header's contents into a namespace" do
        # `module app/greeter` is rewritten to `ModuleDef(App::Greeter)` at
        # parse time, so the whole semantic phase needs no changes. `import`
        # stays outside it: an imported file carries its own header, and
        # processing it while scoped inside this one would nest the two.
        nodes = parse("module app/greeter\nimport app/user\nimport app/other::*\ndef polite\nend").as(Expressions)
        nodes.expressions[0].should be_a(ModuleHeader)
        nodes.expressions[1].should be_a(ImportDecl)
        nodes.expressions[2].as(ImportDecl).glob?.should be_true

        mod = nodes.expressions[3].as(ModuleDef)
        mod.name.should eq(Path.new(["App", "Greeter"]))
        mod.iyi_unit?.should be_true

        body = mod.body.as(Expressions).expressions
        # `extend self`, so a module-level `def` is a function of the module;
        # then the scope the glob import makes, inside the module and so no
        # further than it.
        body[0].should be_a(Extend)
        body[1].should be_a(UsingDecl)
        body[2].should be_a(Def)
      end

      it "leaves a Crystal module alone" do
        mod = parse("module Foo\nend").as(ModuleDef)
        mod.iyi_unit?.should be_false
      end

      it_parses "import app/user", ImportDecl.new(["app", "user"])
      # One keyword: an import that names anything carries the scope it
      # makes beside it.
      it_parses "import app/greeter::*", [ImportDecl.new(["app", "greeter"], glob: true), UsingDecl.new(["app", "greeter"], nil)]
      it_parses "import app/greeter::{polite}", [ImportDecl.new(["app", "greeter"], ["polite"]), UsingDecl.new(["app", "greeter"], ["polite"])]
      it_parses "import app/greeter::{polite, Greet}", [ImportDecl.new(["app", "greeter"], ["polite", "Greet"]), UsingDecl.new(["app", "greeter"], ["polite", "Greet"])]
      it_parses "import a/b/c::*", [ImportDecl.new(["a", "b", "c"], glob: true), UsingDecl.new(["a", "b", "c"], nil)]
      it_parses "pub import app/greeter", ImportDecl.new(["app", "greeter"]).tap(&.exported=(true))

      it "puts an import's scope inside the type whose body it is written in" do
        nodes = parse("class Box
  import std/path::{Path}
end").as(ClassDef)
        body = nodes.body.as(Expressions).expressions
        body[0].as(ImportDecl).names.should eq(["Path"])
        body[1].as(UsingDecl).names.should eq(["Path"])
      end

      assert_syntax_error "import app/greeter::polite", "after `::` an import lists the names it brings into scope"
      assert_syntax_error "import app/greeter::{}", "expected a name to bring into scope"
      assert_syntax_error "import app/greeter::{polite,}", "expected a name to bring into scope"

      # `pub import` hands a module on whole; names in scope are the module's
      # own and never pass to its importers.
      assert_syntax_error "pub import app/greeter::{polite}", "`pub import` re-exports app/greeter whole"
      assert_syntax_error "pub import app/greeter::*", "`import app/greeter::*` beside it"

      # `using` is gone, and the refusal is the line that replaces it.
      it "refuses `using` in a .iyi file with the import that replaced it" do
        expect_raises(SyntaxException, "`using` is gone: one keyword loads a module and names what it brings into scope, so this line is `import app/greeter::*`") do
          parse("using app/greeter", filename: "x.iyi")
        end
        expect_raises(SyntaxException, "so this line is `import app/greeter::{polite, Greet}`") do
          parse("using app/greeter::{polite, Greet}", filename: "x.iyi")
        end
      end

      it "refuses `using` as a name in a .iyi file, where it is still a keyword" do
        expect_raises(SyntaxException, "can't import inside def") do
          parse("def f(using = 1)\n  using + 1\nend", filename: "x.iyi")
        end
      end

      # And the line as an edit: the directive's span and its replacement,
      # which `check -f json` hands an agent and the editor a quick fix.
      it "carries the replacing line as a suggested edit" do
        ex = expect_raises(SyntaxException) { parse("puts 1\nusing app/greeter::{polite} # kept\n", filename: "x.iyi") }
        ex.line_number.should eq(2)
        ex.column_number.should eq(1)
        ex.size.should eq("using app/greeter::{polite}".size)
        ex.suggestion.should eq("import app/greeter::{polite}")
      end

      it "offers no edit for a directive written over several lines" do
        ex = expect_raises(SyntaxException) { parse("using app/greeter::{\n  polite\n}\n", filename: "x.iyi") }
        ex.suggestion.should be_nil
      end

      # In a `.cr` file `using` is a name, as in Crystal.
      it_parses "def f(using = 1); using + 1; end", Def.new("f", [Arg.new("using", 1.int32)], Call.new("using".var, "+", 1.int32))
      it_parses "using = 1; using", [Assign.new("using".var, 1.int32), "using".var]
      it_parses "foo(using: :x)", Call.new("foo", named_args: [NamedArgument.new("using", "x".symbol)])
      it_parses "def using; end", Def.new("using")
      it_parses "using app/greeter", Call.new("using", Call.new("app".call, "/", "greeter".call))

      # iyi: a module path segment has to survive the round trip to the type
      # name it is reached by, `app/greeter` <-> `App::Greeter` (SPEC.md IV.6
      # #6). `camelcase` makes an upper-case letter only where a group starts,
      # so requiring every group to start with a letter is what makes the name
      # splittable back into a path.
      it "parses a module path whose segments round-trip to a type name" do
        {
          "app/json_parser" => ["app", "json_parser"],
          "app/v1"          => ["app", "v1"],
          "app/x9y"         => ["app", "x9y"],
          "a_b_c"           => ["a_b_c"],
        }.each do |path, segments|
          nodes = parse("module #{path}").as(Expressions)
          nodes.expressions[0].as(ModuleHeader).path.should eq(segments)
        end
      end

      # iyi: one file, one module. A second header used to be accepted, and the
      # file emitted a single artifact under the first module's name carrying
      # both modules' exports: the second module's functions were exported by
      # the first, and the second had no artifact at all.
      assert_syntax_error "module app/one\nmodule app/two", "a file declares one module"
      assert_syntax_error "module app/one\n\nputs 1\n\nmodule app/two", "a file declares one module"
      # A header after code is the file's only header in the wrong place; it
      # was told the file "already declares `no module`".
      assert_syntax_error "import app/lib\nmodule app/two", "the `module` header comes first in a file: `module app/two` goes above every `import`"
      assert_syntax_error "puts 1\nmodule app/two", "the `module` header comes first in a file"
      # iyi: and the header is the file's first line. Inside a body it was
      # read as a header and dropped; inside a `begin` around the file it was
      # taken for the file's and the `begin` went missing.
      assert_syntax_error "class Foo\n  module bar\nend", "`module bar` is a module header"
      assert_syntax_error "if x\n  module bar\nend", "`module bar` is a module header"
      assert_syntax_error "begin\n  module bar\n  puts 1\nend", "`module bar` is a module header"

      # A segment that *starts* with a keyword leaves the lexer through an
      # early return which skips the reset of `@slash_is_regex`, so the `/`
      # after it was read as the start of a regex literal and the file did not
      # parse. `module app/user` worked and `module endpoint/handler` did not,
      # which is a syntax error on an ordinary name.
      it "parses a path whose segments begin with a keyword" do
        {
          "endpoint/handler" => ["endpoint", "handler"],
          "libs/parser"      => ["libs", "parser"],
          "defs/thing"       => ["defs", "thing"],
          "class1/x"         => ["class1", "x"],
          "app/ifs"          => ["app", "ifs"],
        }.each do |path, segments|
          nodes = parse("module #{path}").as(Expressions)
          nodes.expressions[0].as(ModuleHeader).path.should eq(segments)
        end

        nodes = parse("module app/x\nimport libs/parser\nimport endpoint/handler::*\ndef f\nend").as(Expressions)
        nodes.expressions[1].as(ImportDecl).path.should eq(["libs", "parser"])
        body = nodes.expressions[3].as(ModuleDef).body.as(Expressions).expressions
        body[1].as(UsingDecl).path.should eq(["endpoint", "handler"])
      end

      # `v_1` and `v1` would both be `V1`: the underscore before a digit is
      # dropped. This is the case that makes plain snake_case insufficient.
      assert_syntax_error "module app/v_1", "not lower-case snake_case"
      assert_syntax_error "module app/my__greeter", "not lower-case snake_case"
      assert_syntax_error "module app/my_", "not lower-case snake_case"
      assert_syntax_error "module app/fooBar", "not lower-case snake_case"

      # Checked at the one gate all three directives pass through.
      assert_syntax_error "import app/v_1", "not lower-case snake_case"
      assert_syntax_error "import app/v_1::*", "not lower-case snake_case"

      it_parses "trait Greet\nend", TraitDef.new(Path.new(["Greet"]))
      it_parses "pub trait Greet\nend", TraitDef.new(Path.new(["Greet"]), exported: true)

      # iyi: being abstract and being reachable are different questions — one
      # says the type cannot be instantiated, the other says who may name it —
      # and a boundary needs both at once: a bound `abstract class` is a type a
      # consumer subclasses and therefore has to be able to write (SPEC.md
      # IV.2).
      it "parses a pub abstract class" do
        node = parse("pub abstract class Sheet
end").as(ClassDef)
        node.abstract?.should be_true
        node.exported?.should be_true
      end

      it "parses a pub abstract struct" do
        node = parse("pub abstract struct Sheet
end").as(ClassDef)
        node.abstract?.should be_true
        node.struct?.should be_true
        node.exported?.should be_true
      end

      assert_syntax_error "pub abstract module Sheet\nend",
        "`pub abstract` takes a class, a struct or a def"

      it "keeps an impl or a trait written in a macro body inside the macro" do
        node = parse("macro derived(declaration)\n  impl Greet for {{declaration[:name].id}}\n    def greet\n    end\n  end\n\n  def after\n  end\nend", filename: "x.iyi").as(Macro)
        node.body.to_s.should contain("def after")
        node = parse("macro traited\n  trait Greet\n    abstract def greet : String\n  end\n\n  def after\n  end\nend", filename: "x.iyi").as(Macro)
        node.body.to_s.should contain("def after")
      end

      it "leaves impl a name in a Crystal file's macro body" do
        node = parse("macro named\n  impl = 1\n  trait = 2\nend", filename: "x.cr").as(Macro)
        node.body.to_s.should contain("trait = 2")
      end

      it "closes a block with end! inside a macro body" do
        node = parse("macro define_sum\n  def sum : Int32 | Fail\n    each_item do |i|\n    end!\n    1\n  end\n\n  def after\n  end\nend", filename: "x.iyi").as(Macro)
        node.body.to_s.should contain("def after")
      end

      it "parses an impl" do
        node = parse("impl Greet for User\ndef greet\nend\nend").as(ImplDef)
        node.trait.should eq(Path.new(["Greet"]))
        node.target.should eq(Path.new(["User"]))
        node.type_vars.should be_nil
      end

      # iyi: `trait Ord : Eq` — a trait requiring another trait (SPEC.md II.6).
      it "parses a supertrait" do
        node = parse("trait Ord : Eq\nend").as(TraitDef)
        node.supertraits.should eq([Path.new(["Eq"])] of ASTNode)
      end

      it "parses several supertraits" do
        node = parse("trait Ord : Eq, Show\nend").as(TraitDef)
        node.supertraits.should eq([Path.new(["Eq"]), Path.new(["Show"])] of ASTNode)
      end

      it "parses a supertrait on a trait with parameters" do
        node = parse("trait Into(T) : Show\nend").as(TraitDef)
        node.type_vars.should eq(["T"])
        node.supertraits.should eq([Path.new(["Show"])] of ASTNode)
      end

      it "parses a namespaced supertrait" do
        node = parse("trait Ord : App::Cmp::Eq\nend").as(TraitDef)
        node.supertraits.should eq([Path.new(["App", "Cmp", "Eq"])] of ASTNode)
      end

      # Read as a path, the supertrait stopped at `Cmp` and the `(` was
      # "expecting any of these tokens: ;, NEWLINE, SPACE (not '(')".
      it "parses a parameterised supertrait" do
        node = parse("trait Ord(T) : Cmp(T)\nend").as(TraitDef)
        node.supertraits.should eq([Generic.new(Path.new(["Cmp"]), [Path.new(["T"])] of ASTNode)] of ASTNode)
      end

      it "leaves a trait without supertraits alone" do
        parse("trait Greet\nend").as(TraitDef).supertraits.should be_nil
      end

      assert_syntax_error "trait Ord :\nend", "expecting token 'CONST'"

      # iyi: `type Elem` — an associated type (SPEC.md II.6).
      it "parses an associated type declared by a trait" do
        node = parse("trait Container\ntype Elem\nend").as(TraitDef)
        node.assoc_types.should eq(["Elem"])
        decl = node.body.as(AssocTypeDecl)
        decl.name.should eq("Elem")
        decl.value.should be_nil
      end

      it "parses the answer an impl gives" do
        node = parse("impl Container for N\ntype Elem = String\nend").as(ImplDef)
        node.assoc_types.should eq({"Elem" => Path.new(["String"])} of String => ASTNode)
      end

      it "leaves a trait and an impl without associated types alone" do
        parse("trait Greet\nend").as(TraitDef).assoc_types.should be_nil
        parse("impl Greet for User\nend").as(ImplDef).assoc_types.should be_nil
      end

      it "keeps `type` a method call outside a trait or an impl" do
        # Crystal has no statement-level `type` outside `lib`, so this has
        # always been a call and stays one.
        parse("type Elem").should be_a(Call)
      end

      assert_syntax_error "trait Container\ntype Elem = String\nend",
        "a trait declares an associated type, it does not answer it"
      assert_syntax_error "impl Container for N\ntype Elem\nend",
        "an impl has to answer the associated type Elem"
      assert_syntax_error "impl Container for N\ntype Elem = String\ntype Elem = Int32\nend",
        "duplicate associated type Elem"
      assert_syntax_error "trait Container\ntype Elem\ntype Elem\nend",
        "duplicate associated type Elem"

      it "parses an impl of a trait with parameters" do
        node = parse("impl Into(String) for User\nend").as(ImplDef)
        node.trait.should eq(Path.new(["Into"]))
        node.trait_args.should eq([Path.new(["String"])] of ASTNode)
        node.target.should eq(Path.new(["User"]))
      end

      it "parses nested type arguments on the trait" do
        node = parse("impl Into(Array(String)) for User\nend").as(ImplDef)
        node.trait_args.should eq([Generic.new(Path.new(["Array"]), [Path.new(["String"])] of ASTNode)] of ASTNode)
      end

      it "leaves an impl without parameters alone" do
        parse("impl Greet for User\nend").as(ImplDef).trait_args.should be_nil
      end

      it "parses a generic impl" do
        node = parse("impl Show for Box(T) forall T\nend").as(ImplDef)
        node.target.should eq(Generic.new(Path.new(["Box"]), [Path.new(["T"])] of ASTNode))
        node.type_vars.should eq(["T"])
        node.type_var_bounds.should be_nil
      end

      it "parses a generic impl with several parameters" do
        node = parse("impl Show for Pair(X, Y) forall X, Y\nend").as(ImplDef)
        node.type_vars.should eq(["X", "Y"])
      end

      it "parses bounds on a generic impl" do
        node = parse("impl Show for Pair(X, Y) forall X : Show, Y\nend").as(ImplDef)
        node.type_vars.should eq(["X", "Y"])
        node.type_var_bounds.should eq({"X" => Path.new(["Show"])})
      end

      assert_syntax_error "impl Show for Box(T) forall\nend", "expecting token 'CONST'"
      assert_syntax_error "impl Show for Box(T) forall T :\nend", "expecting token 'CONST'"

      it "parses a bound on a def's free variable" do
        node = parse("def f(x : T) forall T : Show\nend").as(Def)
        node.free_vars.should eq(["T"])
        node.free_var_bounds.should eq({"T" => Path.new(["Show"])})
      end

      it "parses a bound on the return type of a block parameter" do
        # The shape the Kemal router is written in: the bound is on what the
        # block returns, not on anything in the parameter list.
        node = parse("def add_route(path : String, &block : Ctx -> B) : Nil forall B : IntoBody\nend").as(Def)
        node.free_vars.should eq(["B"])
        node.free_var_bounds.should eq({"B" => Path.new(["IntoBody"])})
      end

      it "parses a namespaced bound" do
        node = parse("def f(x : T) forall T : App::Show::Showable\nend").as(Def)
        node.free_var_bounds.should eq({"T" => Path.new(["App", "Show", "Showable"])})
      end

      it "parses a forall list where only some names are bounded" do
        node = parse("def f(a : A, b : B) forall A : Show, B\nend").as(Def)
        node.free_vars.should eq(["A", "B"])
        node.free_var_bounds.should eq({"A" => Path.new(["Show"])})
      end

      it "leaves an unbounded forall alone" do
        node = parse("def f(x : T) forall T\nend").as(Def)
        node.free_vars.should eq(["T"])
        node.free_var_bounds.should be_nil
      end

      # A bound read as a path stopped at `Into`, so any `Into` met it, and
      # `(String)` was left to be the body's first statement.
      it "parses a parameterised bound" do
        into_string = Generic.new(Path.new(["Into"]), [Path.new(["String"])] of ASTNode)
        node = parse("def f(x : T) forall T : Into(String)\nend").as(Def)
        node.free_var_bounds.should eq({"T" => into_string} of String => ASTNode)
        node.body.should eq(Nop.new)
        node = parse("def go : Nil where Elem : Into(String)\nend").as(Def)
        node.where_bounds.should eq({"Elem" => into_string} of String => ASTNode)
        node.body.should eq(Nop.new)
      end

      assert_syntax_error "def f(x : T) forall T :\nend", "expecting token 'CONST'"

      # iyi: `where Elem : Comparable` — a bound on a name the method did not
      # introduce (SPEC.md II.6).
      it "parses a where bound" do
        node = parse("def max : Elem where Elem : Comparable\nend").as(Def)
        node.where_bounds.should eq({"Elem" => Path.new(["Comparable"])} of String => ASTNode)
        node.free_vars.should be_nil
      end

      it "parses several where bounds" do
        node = parse("def go : Nil where Elem : Show, Key : Hashable\nend").as(Def)
        node.where_bounds.should eq({
          "Elem" => Path.new(["Show"]),
          "Key"  => Path.new(["Hashable"]),
        } of String => ASTNode)
      end

      it "parses a namespaced where bound" do
        node = parse("def go : Nil where Elem : App::Show::Showable\nend").as(Def)
        node.where_bounds.should eq({"Elem" => Path.new(["App", "Show", "Showable"])} of String => ASTNode)
      end

      it "parses forall and where on the same def" do
        # They do different jobs: `forall` introduces U, `where` bounds Elem,
        # which the enclosing trait introduced.
        node = parse("def both(x : U) : U forall U where Elem : Cmp\nend").as(Def)
        node.free_vars.should eq(["U"])
        node.where_bounds.should eq({"Elem" => Path.new(["Cmp"])} of String => ASTNode)
      end

      it "leaves a def without where bounds alone" do
        parse("def f\nend").as(Def).where_bounds.should be_nil
      end

      assert_syntax_error "def go : Nil where Elem : Cmp, Elem : Cmp\nend",
        "duplicate `where` bound for Elem"
      assert_syntax_error "def go : Nil where Elem\nend", "expecting token ':'"
      assert_syntax_error "def go : Nil where\nend", "expecting token 'CONST'"

      # `!` is not part of a name in iyi (SPEC III.1.7, decision A), so that
      # postfix `!` is free to mean error propagation. The mode comes from the
      # file extension: the very same source stays legal Crystal.
      it "rejects `!` at the end of a def name" do
        # The one place the naming convention is still explained: after a `def`
        # name there is nothing to propagate, so a stray-token error would be
        # useless to whoever wrote a Crystal-style mutating name.
        expect_raises(SyntaxException, "`!` can't be part of a name in iyi") do
          parse("def sort!\nend", filename: "x.iyi")
        end
      end

      it "rejects `!` at the end of a def name with a receiver" do
        expect_raises(SyntaxException, "`!` can't be part of a name in iyi") do
          parse("def self.sort!\nend", filename: "x.iyi")
        end
      end

      # `.or` and `.or_panic` are the recovery the compiler knows by name at
      # the call site, so a method of either name could never be called:
      # `def or` compiled and every call to it was refused as a recovery.
      it "rejects a def named or or or_panic" do
        {"def or(x)\nend", "def self.or_panic\nend"}.each do |source|
          expect_raises(SyntaxException, "is a reserved name in iyi") do
            parse(source, filename: "x.iyi")
          end
        end
        parse("def or(x)\nend", filename: "x.cr")
      end

      # A bare `group do ... end` is the compiler's task group (III.4.9), so
      # a class's own `def group` compiled and its call was lowered as one:
      # "undefined method 'join' for Spawner". The prelude's is the group.
      it "rejects a def named group outside the prelude" do
        {"def group(&)\nend", "def self.group\nend"}.each do |source|
          expect_raises(SyntaxException, "`group` is a reserved name in iyi") do
            parse(source, filename: "x.iyi")
          end
        end
        parse("def group(&)\nend", filename: "x.cr")
        parse("def group(&)\nend", filename: File.expand_path("../../../src/iyi/concurrency.iyi", __DIR__))
      end

      # A bodiless `def` in a trait, with another `def` under it: the
      # requirement wanted `abstract`, and the nested-def report says so.
      it "explains a bodiless def in a trait" do
        expect_raises(SyntaxException, "the `def` above it has no `end`") do
          parse("trait Shape\n  def area : Float64\n  def name : String\nend", filename: "x.iyi")
        end
      end

      # A Crystal bang method called with a block: the `!` reads as a
      # propagation and the block has nothing to attach to. Said as the
      # naming rule rather than as the stray `{`.
      it "explains a bang method called with a block" do
        {"a.sort_by! { |x| x }", "a.sort_by! do |x|\n  x\nend", "a.sort_by!() { |x| x }"}.each do |source|
          expect_raises(SyntaxException, "`sort_by!` is not a method here") do
            parse(source, filename: "x.iyi")
          end
        end
        # An argument list after the `!` was told it "takes no block".
        expect_raises(SyntaxException, "`nomacro!` is not a method here: `!` propagates an error, and takes no arguments") do
          parse("nomacro!(1)", filename: "x.iyi")
        end
      end

      # Three more arrivals, each a sentence rather than the token the
      # parser wanted: another language's return arrow, its lowercase
      # type names, and `else if` taking the one `end` written. A `.cr`
      # keeps the parse it always had.
      it "explains a `->` return type" do
        expect_raises(SyntaxException, "a return type is `: Type` here, not `-> Type`") do
          parse("def f(a : Int32) -> Int32\n  a\nend", filename: "x.iyi")
        end
        expect_raises(SyntaxException, "a return type is `: Type` here, not `-> Type`") do
          parse("def f -> Int32\n  1\nend", filename: "x.iyi")
        end
        ex = expect_raises(SyntaxException) { parse("def f(a : Int32) -> Int32\n  a\nend", filename: "x.cr") }
        ex.message.to_s.should_not contain("a return type is")
      end

      it "explains a lowercase type name" do
        expect_raises(SyntaxException, "a type name is capitalised here - `Int32`") do
          parse("def f(a : int32) : Int32\n  a\nend", filename: "x.iyi")
        end
        expect_raises(SyntaxException, "a type name is capitalised here - `Bool`") do
          parse("def f : bool\n  true\nend", filename: "x.iyi")
        end
      end

      # A constant compared with `<` is a comparison, spaced or not before a
      # lowercase or a literal; only `Array<Int32>`'s touching shape is the
      # other languages' type arguments.
      it "reads a constant compared with < as a comparison" do
        parse("Level::Info < Level::Error", filename: "x.iyi")
        parse("Float32::MIN < 0.0_f32", filename: "x.iyi")
        parse("A<b", filename: "x.iyi")
      end

      # Habits of other languages that were bare token errors, or errors
      # far from what was written (HuntDiag3).
      it "names the spelling of another language's syntax" do
        {
          "// say hi\nputs 1\n"                                    => "`//` opens no comment here: a comment starts with `#`",
          "/* say hi */\nputs 1\n"                                 => "`/*` opens no comment here",
          "trait G\n  def g : String\nend\nputs 1\n"               => "`def g : String` has no `end` of its own: it took the trait's `end`",
          "impl G for U {\n  def g : String\n    \"\"\n  end\n}\n" => "`{` opens no body here",
          "def f : Int32 | E\n  x = g()?\n  x\nend\n"              => "an error propagates with an attached `!`: `g()!`",
          "fn main() {\n  puts 1\n}\n"                             => "there is no `fn`: a function is `def main(args) : Type`",
          "package main\nputs 1\n"                                 => "there is no `package`",
          "println!(\"{}\", 1)\n"                                  => "`println!` is Rust's macro",
          "v = vec![1, 2]\n"                                       => "`vec!` is Rust's macro",
          "assert_eq!(1, 2)\n"                                     => "`assert_eq!` is Rust's macro, and iyi has none of those: `assert_eq a, b, \"why\"` panics showing both values",
          "def add(a, b):\n  a + b\nend\n"                         => "a block is not opened with `:` and indentation",
          "x = 3\nif x > 1:\n  puts x\nend\n"                      => "a block is not opened with `:` and indentation",
          "case 3\nin 1 then puts 1\nend\n"                        => "`in 1` matches a value, and `in` matches types: a value is matched with `when 1 then ...`",
          "x = 3\nmatch x\nin 1 then puts 1\nend\n"                => "`match` at line 2 is a call here",
          "x := 5\n"                                               => "there is no `:=`",
          "interface Greet\n  abstract def g : String\nend\n"      => "there is no `interface`: a set of required methods is a `trait`",
          "xs = Array<Int32>.new\n"                                => "type arguments are written in parentheses: `Array(Int32)`",
          "def first<T>(xs : Array(T)) : T\n  xs[0]\nend\n"        => "`def first(xs : Array(T)) : T forall T`",
          "x = Some(1)\n"                                          => "there is no `Some(...)`",
          "x = 5\ny = x as Int64\n"                                => "`as` is a method call here, not an operator: `x.as(Int64)`",
          "puts f\"hi {x}\"\n"                                     => "there is no `f\"...\"` prefix",
          "Puts \"x\"\n"                                           => "`Puts` is a constant, and the name of a call is lower-case: `puts \"...\"`",
          "export def f : Int32\n  1\nend\n"                       => "there is no `export`: `pub def f : Int32`",
          "def f(a : i32) : Int32\n  a\nend\n"                     => "Rust's `i32` is `Int32` here",
        }.each do |code, message|
          expect_raises(SyntaxException, message) { parse(code, filename: "x.iyi") }
        end
        # A `.cr` file keeps the other library's reading.
        parse("x = 7 // 2\n", filename: "x.cr")
      end

      # The rest of HuntDiag3's: import paths, braced bodies, type headers,
      # impl lists, `where` on a function and Rust's `::` call.
      it "names the iyi spelling of an import path, a header and an impl" do
        {
          "import app/util.iyi\n"                                           => "a module path has no extension: `import app/util`",
          "import \"app/util\"\n"                                           => "an import path is not quoted: `import app/util`",
          "import ./app/util\n"                                             => "has no `./` or `../`: `import app/util`",
          "import App::Util\n"                                              => "is how the module is named after it: `import app/util`",
          "import app\\util\n"                                              => "path segments are separated by `/`: `import app/util`",
          "import app/util as u\n"                                          => "an import is not renamed",
          "def f : Int32\n  if err != nil {\n    return 0\n  }\n  1\nend\n" => "a body is not braced: `if err != nil` ends its line",
          "i = 0\nwhile i < 3 {\n  i += 1\n}\n"                             => "a body is not braced: `while i < 3`",
          "module app/dash-name\n"                                          => "module path segment 'dash-name' has a `-`",
          "module App::Upper\n\npub def hi : String\n  \"\"\nend\n"         => "a file's module header is its lower-case path, `module app/upper`",
          "struct U : Greet\nend\n"                                         => "not in its header: `impl Greet for U`",
          "struct U implements Greet\nend\n"                                => "not in its header: `impl Greet for U`",
          "impl Greet, Loud for U\nend\n"                                   => "`impl Greet for U` and `impl Loud for U`",
          "impl Greet for U, V\nend\n"                                      => "`impl Greet for U` and `impl Greet for V`",
          "impl Point\nend\n"                                               => "`impl Point` has no trait",
          "def f : (Int32, String)\n  return 1, \"a\"\nend\n"               => "a tuple, `Tuple(Int32, String)`",
          "def hello(x : T) : String where T : Greet\n  \"\"\nend\n"        => "introduced by `forall`, which takes the same bounds: `forall T : Greet`",
          "puts App::Util::helper(1)\n"                                     => "a module's function is called with `.`: `App::Util.helper`",
        }.each do |code, message|
          expect_raises(SyntaxException, message) { parse(code, filename: "x.iyi") }
        end
        # Each carries its edit, which `iyi fix` applies.
        ex = expect_raises(SyntaxException) { parse("import \"app/util\"::{helper}\n", filename: "x.iyi") }
        {ex.size, ex.suggestion}.should eq({17, "import app/util"})
      end

      # `where` that bounds nothing: beside a function's own `forall` it was
      # let through, and on an `abstract def` it was dropped, so `Elem =
      # Float64` met `where Elem : Show` and the call printed 1.5.
      it "refuses `where` beside a function's forall and on a requirement" do
        ex = expect_raises(SyntaxException, "introduced by `forall`, which takes the same bounds: `forall T : Greet`") do
          parse("def hello(x : T) : String forall T where T : Greet\n  \"\"\nend\n", filename: "x.iyi")
        end
        ex.suggestion.should be_nil
        expect_raises(SyntaxException, "`where` can't bound a requirement: every impl answers an `abstract def`") do
          parse("trait Bag\n  type Elem\n  abstract def first : Elem where Elem : Show\nend\n", filename: "x.iyi")
        end
      end

      # A constant after `{} of K => V` was read as a second value type and
      # refused as a list of types (#321); a key's list is one still.
      it "reads a constant after an `of` literal as the next argument" do
        parse("ZERO = 0\ntotal({} of String => Int32, ZERO)\n", filename: "x.iyi").should eq(Expressions.new([
          Assign.new("ZERO".path, 0.int32),
          Call.new("total", HashLiteral.new(of: HashLiteral::Entry.new("String".path, "Int32".path)), "ZERO".path),
        ] of ASTNode))
        expect_raises(SyntaxException, "a tuple, `Tuple(String, Int32)`") do
          parse("x = {} of String, Int32 => Int32\n", filename: "x.iyi")
        end
      end

      # A unary operator reaches across a newline for its operand, so a stray
      # `!` before the header read it as `!(module x)`: past the one-module
      # rule, never typed, and codegen died on "has no type".
      it "refuses a declaration as a unary operand" do
        expect_raises(SyntaxException, "unexpected '!': a module header is a declaration, not a value to negate") do
          parse("!\nmodule x\n\nputs 1\n", filename: "x.iyi")
        end
        expect_raises(SyntaxException, "unexpected '-': a def is a declaration") do
          parse("module z\n\n-\ndef f\n  1\nend\n", filename: "z.iyi")
        end
      end

      it "explains `else if` when the outer `if` is left open" do
        expect_raises(SyntaxException, "`else if` at line 3 opens a second `if` that needs its own `end`; `elsif` is the spelling here") do
          parse("if true\n  1\nelse if false\n  2\nend\n", filename: "x.iyi")
        end
        # Closed properly it is legal, and a plain missing `end` says nothing about it.
        parse("if true\n  1\nelse if false\n  2\nend\nend\n", filename: "x.iyi")
        ex = expect_raises(SyntaxException) { parse("if true\n  1\nelsif false\n  2\n", filename: "x.iyi") }
        ex.message.to_s.should_not contain("else if")
      end

      # iyi: `expr!` — the propagation operator the name was freed for
      # (SPEC.md III.1.2). At a call site `!` is now the operator, which is the
      # whole reason it was taken out of names.
      it "reads `!` after a call as propagation" do
        node = parse("a.sort!", filename: "x.iyi").as(Propagate)
        node.exp.should be_a(Call)
        node.exp.as(Call).name.should eq("sort")
      end

      it "reads `!` after a call with arguments" do
        parse("read(path)!", filename: "x.iyi").as(Propagate).exp.as(Call).name.should eq("read")
      end

      it "chains a method onto a propagated value" do
        node = parse("read(path)!.strip", filename: "x.iyi").as(Call)
        node.name.should eq("strip")
        node.obj.should be_a(Propagate)
      end

      it "propagates twice in one expression" do
        node = parse("parse(read(path)!)!", filename: "x.iyi").as(Propagate)
        node.exp.as(Call).args[0].should be_a(Propagate)
      end

      it "leaves `!` with a space before it as the unary operator" do
        # `f !x` has always meant `f(!x)`, and still does: only an attached
        # `!` propagates.
        node = parse("f !x", filename: "x.iyi").as(Call)
        node.name.should eq("f")
        node.args[0].should be_a(Not)
      end

      # `v = g(-1) !` propagated: the argument list swallows the space after
      # its `)`, so the `!` arrived looking attached. A detached `!` that
      # negates nothing is refused, naming the attached form.
      it "refuses a detached `!` with nothing after it" do
        {"v = g(-1) !", "v = g(-1) !\nv", "(w) !", "w.itself !\n1", "[g(x) !]"}.each do |source|
          expect_raises(SyntaxException, "a `!` with a space before it doesn't propagate: write it attached") do
            parse(source, filename: "x.iyi")
          end
        end
        expect_raises(SyntaxException, "write it attached, `g(-1)!`") do
          parse("v = g(-1) !", filename: "x.iyi")
        end
        parse("v = g(-1)!", filename: "x.iyi").as(Assign).value.should be_a(Propagate)
      end

      it "leaves a Crystal file's `!` alone" do
        parse("a.sort!", filename: "x.cr").as(Call).name.should eq("sort!")
      end

      it "keeps `!` in a name in a Crystal file" do
        parse("def sort!\nend", filename: "x.cr").as(Def).name.should eq("sort!")
      end

      it "leaves the other uses of `!` and `?` alone" do
        parse("!a", filename: "x.iyi").should eq(Not.new("a".call))
        parse("a != b", filename: "x.iyi").as(Call).name.should eq("!=")
        parse("a.empty?", filename: "x.iyi").as(Call).name.should eq("empty?")
      end

      # iyi: `.or(default)` and `.or_panic` (SPEC.md III.1.3). Recognised by
      # name rather than dispatched, because by II.1 an ordinary call on
      # `Int32 | ConfigError` would demand the method from *both* members.
      it "reads `.or` as recovery" do
        node = parse("read(path).or(8080)", filename: "x.iyi").as(Recover)
        node.exp.as(Call).name.should eq("read")
        node.default.should eq(8080.int32)
        node.panic?.should be_false
      end

      it "reads `.or_panic` as recovery with no default" do
        node = parse("read(path).or_panic", filename: "x.iyi").as(Recover)
        node.exp.as(Call).name.should eq("read")
        node.default.should be_nil
        node.panic?.should be_true
      end

      it "accepts empty parentheses after `.or_panic`" do
        parse("read(path).or_panic()", filename: "x.iyi").as(Recover).panic?.should be_true
      end

      # It was "expecting token ')', not 'DELIMITER_START'".
      it "says `.or_panic` takes no argument" do
        expect_raises(SyntaxException, "`.or_panic` takes no argument: it panics with the error's own `message`") do
          parse(%(read(path).or_panic("msg")), filename: "x.iyi")
        end
      end

      it "requires a default in parentheses after `.or`" do
        expect_raises(SyntaxException, "`.or` takes the default to use when the value is an error") do
          parse("read(path).or 8080", filename: "x.iyi")
        end
      end

      it "chains a method onto a recovered value" do
        node = parse("read(path).or(8080).to_s", filename: "x.iyi").as(Call)
        node.name.should eq("to_s")
        node.obj.should be_a(Recover)
      end

      it "recovers from a propagated value" do
        parse("read(path)!.or(8080)", filename: "x.iyi").as(Recover).exp.should be_a(Propagate)
      end

      it "writes recovery back the way it was written" do
        parse("read(path).or(8080)", filename: "x.iyi").to_s.should eq("read(path).or(8080)")
        parse("read(path).or_panic", filename: "x.iyi").to_s.should eq("read(path).or_panic")
      end

      # iyi: `method_missing` is gone (SPEC.md III.3). It needs a method set
      # open to names nobody declared, and R-3 closes that by construction.
      it "rejects `macro method_missing`" do
        expect_raises(SyntaxException, "`method_missing` doesn't exist in iyi") do
          parse("macro method_missing(call)\n  0\nend", filename: "x.iyi")
        end
      end

      it "rejects `macro method_missing` inside a type" do
        expect_raises(SyntaxException, "`method_missing` doesn't exist in iyi") do
          parse("struct Ghost\n  macro method_missing(call)\n    0\n  end\nend", filename: "x.iyi")
        end
      end

      it "leaves other macros and other hooks alone" do
        parse("macro gen\n  0\nend", filename: "x.iyi").as(Macro).name.should eq("gen")
        parse("macro finished\n  0\nend", filename: "x.iyi").as(Macro).name.should eq("finished")
      end

      it "keeps `method_missing` in a Crystal file" do
        parse("macro method_missing(call)\n  0\nend", filename: "x.cr").as(Macro).name.should eq("method_missing")
      end

      # iyi: `defer` (SPEC.md III.1.4). Recognised by name, so it is reserved in
      # an iyi program and only there.
      it "reads `defer`" do
        node = parse("defer f.close", filename: "x.iyi").as(Defer)
        node.exp.as(Call).name.should eq("close")
      end

      it "writes `defer` back the way it was written" do
        parse("defer f.close", filename: "x.iyi").to_s.should eq("defer f.close")
      end

      it "refuses `!` inside a `defer`" do
        # A `defer` runs while the scope is already being left, possibly
        # carrying an error of its own — Appendix B #7.
        expect_raises(SyntaxException, "`!` can't propagate out of a `defer`") do
          parse("defer close(f)!", filename: "x.iyi")
        end
      end

      # `!` in a proc literal returns from the proc, as `return` there does,
      # and leaves no cleanup; it was refused as leaving the `defer`. A block
      # is the enclosing function's, so `!` in one still is.
      it "propagates out of a proc literal inside a `defer`" do
        node = parse(%(defer (->(s : String) { parse(s)! }).call("x")), filename: "x.iyi").as(Defer)
        node.to_s.should contain("parse(s)!")
        expect_raises(SyntaxException, "`!` can't propagate out of a `defer`") do
          parse("defer items.each { |x| close(x)! }", filename: "x.iyi")
        end
      end

      it "still propagates after the `defer` body has been parsed" do
        node = parse("defer f.close\nread(p)!", filename: "x.iyi").as(Expressions)
        node.expressions[0].should be_a(Defer)
        node.expressions[1].should be_a(Propagate)
      end

      it "leaves a Crystal file's `defer` as an ordinary name" do
        parse("defer = 7", filename: "x.cr").as(Assign).target.as(Var).name.should eq("defer")
        parse("defer f.close", filename: "x.cr").as(Call).name.should eq("defer")
      end

      # iyi: `it` in a `case` branch (SPEC.md III.1.1). The parser is what has to
      # know, because this is where an identifier is decided to be a variable
      # rather than a call.
      it "reads `it` in a case branch as a variable" do
        node = parse("case x\nin Int32 then it\nend", filename: "x.iyi").as(Case)
        node.binds_it?.should be_true
        node.whens[0].body.should be_a(Var)
      end

      it "reads `it` in a `when` branch and in the else" do
        node = parse("case x\nwhen Int32 then it\nelse it\nend", filename: "x.iyi").as(Case)
        node.whens[0].body.should be_a(Var)
        node.else.should be_a(Var)
      end

      it "leaves `it` alone where a case has a tuple subject" do
        # No single value to name, so it is left a call rather than given one of
        # the elements.
        node = parse("case {a, b}\nin {Int32, Int32} then it\nend", filename: "x.iyi").as(Case)
        node.binds_it?.should be_false
        node.whens[0].body.should be_a(Call)
      end

      it "leaves `it` alone in a case with no subject" do
        node = parse("case\nwhen a then it\nend", filename: "x.iyi").as(Case)
        node.binds_it?.should be_false
        node.whens[0].body.should be_a(Call)
      end

      it "leaves a Crystal file's `it` as an ordinary call" do
        node = parse("case x\nwhen Int32 then it\nend", filename: "x.cr").as(Case)
        node.binds_it?.should be_false
        node.whens[0].body.should be_a(Call)
      end

      it "leaves a Crystal file's `.or` as an ordinary call" do
        # The gate really is the file extension: nothing here reserves the name
        # for a program that never asked for iyi.
        node = parse("read(path).or(8080)", filename: "x.cr").as(Call)
        node.name.should eq("or")
        node.args[0].should eq(8080.int32)
        parse("read(path).or_panic", filename: "x.cr").as(Call).name.should eq("or_panic")
      end
    end
  end
end
