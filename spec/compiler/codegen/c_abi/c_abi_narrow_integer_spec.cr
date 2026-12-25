{% skip_file if flag?(:win32) %}
require "../../../spec_helper"

# An integer narrower than an `int` is extended by whoever passes it: the C side reads 32 bits of its register.
describe "Code gen: C ABI of narrow integers" do
  it "extends the arguments of a lib fun by their sign, and says so of the result" do
    str = codegen(<<-CODE).to_s
      lib LibFoo
        fun foo(a : Int8, b : UInt8, c : Int16, d : UInt16, e : Int32, f : Bool) : Int16
      end

      LibFoo.foo(-1_i8, 1_u8, -2_i16, 2_u16, 3, true)
      CODE
    str.should contain("call i16 @foo(i8 signext -1, i8 zeroext 1, i16 signext -2, i16 zeroext 2, i32 3, i1 zeroext true)")
    str.should contain("declare signext i16 @foo(i8 signext, i8 zeroext, i16 signext, i16 zeroext, i32, i1 zeroext)")
  end

  it "extends an enum by its base type" do
    str = codegen(<<-CODE).to_s
      lib LibFoo
        enum Kind : Int8
          One = 1
        end

        fun foo(a : Kind)
      end

      LibFoo.foo(LibFoo::Kind::One)
      CODE
    str.should contain("declare void @foo(i8 signext)")
  end

  it "leaves a variadic argument to its promotion" do
    str = codegen(<<-CODE).to_s
      lib LibFoo
        fun foo(a : Int8, ...)
      end

      LibFoo.foo(-1_i8, -2_i8)
      CODE
    str.should contain("@foo(i8 signext -1, i32 ")
  end

  it "extends the result of a program's own fun" do
    str = codegen(<<-CODE).to_s
      fun foo(a : Int8, b : UInt16) : Int8
        a
      end

      foo(-1_i8, 2_u16)
      CODE
    str.should match(/define signext i8 @foo\(i8 signext %\w+, i16 zeroext %\w+\)/)
  end

  it "extends the arguments of a proc that may be a C function, and its result" do
    str = codegen(<<-CODE).to_s
      f = ->(a : Int8, b : UInt16) { a }
      f.call(-1_i8, 2_u16)
      CODE
    str.should match(/call i8 %\w+\(i8 signext %?-?\w+, i16 zeroext %?\w+\)/)
    str.should match(/define (internal )?signext i8 /)
  end

  it "passes negative narrow integers to C (for real)" do
    test_c(<<-C, <<-CODE, &.to_i.should eq(-3042))
      int foo(signed char a, short b, unsigned char c, unsigned short d) {
        return a + b * 1000 + c - d;
      }
      C
      lib LibFoo
        fun foo(a : Int8, b : Int16, c : UInt8, d : UInt16) : Int32
      end

      LibFoo.foo(-1_i8, -3_i16, 9_u8, 50_u16)
      CODE
  end
end
