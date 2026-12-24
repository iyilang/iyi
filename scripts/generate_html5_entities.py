#!/usr/bin/env python3
"""Writes `src/std/html5_entities.iyi` from Python's HTML5 named references.

    python3 scripts/generate_html5_entities.py

The table is the one Python's `html.entities.html5` carries, which ships the
WHATWG HTML named character references: 2,125 names with their `;` and 106
legacy names HTML5 also reads without it. This script asserts the counts
before writing, so a Python whose table differs stops here instead of
quietly changing the module.
"""
import html.entities
from pathlib import Path

HTML5 = html.entities.html5
ENTITIES = {}
for key, value in HTML5.items():
    if key.endswith(";"):
        ENTITIES[key[:-1]] = value
LEGACY = sorted(key for key in HTML5 if not key.endswith(";"))
assert len(ENTITIES) == 2125, len(ENTITIES)
assert len(LEGACY) == 106, len(LEGACY)
assert all(name in ENTITIES for name in LEGACY)


def escaped(value: str) -> str:
    return "".join(f"\\u{{{ord(ch):04X}}}" for ch in value)


def case_entries():
    for name in sorted(ENTITIES):
        value = escaped(ENTITIES[name])
        yield f'    when "{name}"\n      "{value}"'


def legacy_entries():
    width = max(len(name) for name in LEGACY)
    for name in LEGACY:
        pad = " " * (width - len(name) + 1)
        yield f'    when "{name}"{pad}then true'


header = f'''# The full HTML5 named character references, and unescaping with them.
#
# `std/html` keeps the 253 names of HTML 4.01 and XML so programs that do not
# need the rest carry no more table. This module carries all 2,125 named
# references of HTML5, including the names that stand for two code points,
# and keeps that table out of programs that do not import it. The table is
# generated from the WHATWG HTML named character references, sorted by name.
#
# ```iyi
# import std/html5_entities::{{HTML5Entities}}
#
# HTML5Entities.named_entity("HilbertSpace")     # => "{ENTITIES["HilbertSpace"]}"
# HTML5Entities.named_entity("ngE")              # => "{ENTITIES["ngE"]}"
# HTML5Entities.unescape("&HilbertSpace; &ngE;") # => "{ENTITIES["HilbertSpace"]} {ENTITIES["ngE"]}"
# HTML5Entities.named_entity("nope")             # => nil
# ```
#
# Names are case-sensitive and are given without their leading `&` or
# trailing `;`. Named references match by the longest name that ends at a
# `;` or is one of the 106 legacy names HTML5 also reads without one;
# numeric references and the Windows-1252 range 0x80 to 0x9F are read as
# `std/html` reads them.

@[Unsafe("unescaping writes the decoded bytes into a String's buffer through the pointer its constructor hands the block")]
module std/html5_entities

# The HTML5 named references and unescaping: every function is on the type,
# nothing to construct.
pub struct HTML5Entities
  # The characters the HTML5 named character reference *name* stands for,
  # without its `&` and `;`, or nil when *name* is not one of the 2,125.
  # Names are case-sensitive. A name can stand for two code points
  # (`ngE` is U+2267 followed by U+0338).
  def self.named_entity(name : String) : String?
    case name
'''

body_tail = '''    else
      nil
    end
  end

  # Whether *name* is one of the legacy names HTML5 also reads without its
  # trailing `;`.
  private def self.legacy_name?(name : String) : Bool
    case name
''' + "\n".join(legacy_entries()) + '''
    else
      false
    end
  end

  # Maps legacy Windows-1252 numeric entity codepoints 0x80..0x9F to Unicode.
  private def self.map_windows_1252(cp : Int32) : Int32
    case cp
    when 0x80; 0x20AC
    when 0x82; 0x201A
    when 0x83; 0x0192
    when 0x84; 0x201E
    when 0x85; 0x2026
    when 0x86; 0x2020
    when 0x87; 0x2021
    when 0x88; 0x02C6
    when 0x89; 0x2030
    when 0x8A; 0x0160
    when 0x8B; 0x2039
    when 0x8C; 0x0152
    when 0x8E; 0x017D
    when 0x91; 0x2018
    when 0x92; 0x2019
    when 0x93; 0x201C
    when 0x94; 0x201D
    when 0x95; 0x2022
    when 0x96; 0x2013
    when 0x97; 0x2014
    when 0x98; 0x02DC
    when 0x99; 0x2122
    when 0x9A; 0x0161
    when 0x9B; 0x203A
    when 0x9C; 0x0153
    when 0x9E; 0x017E
    when 0x9F; 0x0178
    else
      cp
    end
  end

  # Appends UTF-8 encoding of codepoint to byte array.
  # Replaces invalid codepoints (surrogates, 0, > 0x10FFFF) with 0xFFFD.
  private def self.append_codepoint(bytes : Array(UInt8), codepoint : Int32) : Nil
    cp = codepoint
    if cp >= 0x80 && cp <= 0x9F
      cp = map_windows_1252(cp)
    end
    if cp <= 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)
      bytes << 0xEF_u8
      bytes << 0xBF_u8
      bytes << 0xBD_u8
      return
    end
    if cp < 0x80
      bytes << cp.to_u8
    elsif cp < 0x800
      bytes << (0xC0 | (cp >> 6)).to_u8
      bytes << (0x80 | (cp & 0x3F)).to_u8
    elsif cp < 0x10000
      bytes << (0xE0 | (cp >> 12)).to_u8
      bytes << (0x80 | ((cp >> 6) & 0x3F)).to_u8
      bytes << (0x80 | (cp & 0x3F)).to_u8
    else
      bytes << (0xF0 | (cp >> 18)).to_u8
      bytes << (0x80 | ((cp >> 12) & 0x3F)).to_u8
      bytes << (0x80 | ((cp >> 6) & 0x3F)).to_u8
      bytes << (0x80 | (cp & 0x3F)).to_u8
    end
  end

  private def self.hex_val(b : UInt8) : Int32
    if b >= 48_u8 && b <= 57_u8
      (b - 48_u8).to_i
    elsif b >= 65_u8 && b <= 70_u8
      (b - 65_u8 + 10_u8).to_i
    elsif b >= 97_u8 && b <= 102_u8
      (b - 97_u8 + 10_u8).to_i
    else
      -1
    end
  end

  # *string* with its HTML5 character references replaced by the characters
  # they stand for:
  #
  # * the 2,125 named references (`&HilbertSpace;`, `&ngE;`); only the 106
  #   legacy names match without their `;`, and the longest matching name
  #   wins;
  # * decimal (`&#60;`) and hexadecimal (`&#x3c;`, `&#X3C;`) references, the
  #   `;` optional;
  # * `&#128;` to `&#159;` read as Windows-1252, as browsers do;
  # * zero, a surrogate or a number past U+10FFFF becomes U+FFFD.
  #
  # A `&` that starts no reference, and an unknown name, stay as written.
  #
  # ```iyi
  # import std/html5_entities::{HTML5Entities}
  #
  # HTML5Entities.unescape("&ngE; &copy") # => "__UNESCAPE_EXAMPLE__"
  # ```
  def self.unescape(string : String) : String
    return string unless string.includes?("&")

    len = string.bytesize
    bytes = [] of UInt8
    ptr = 0

    while ptr < len
      if string.byte_at(ptr) == 38_u8 # '&'
        start_amp = ptr
        ptr = ptr + 1

        if ptr < len && string.byte_at(ptr) == 35_u8 # '#'
          ptr = ptr + 1
          is_hex = false
          if ptr < len && (string.byte_at(ptr) == 120_u8 || string.byte_at(ptr) == 88_u8)
            is_hex = true
            ptr = ptr + 1
          end

          num_start = ptr
          if is_hex
            while ptr < len && hex_val(string.byte_at(ptr)) >= 0
              ptr = ptr + 1
            end
          else
            while ptr < len && string.byte_at(ptr) >= 48_u8 && string.byte_at(ptr) <= 57_u8
              ptr = ptr + 1
            end
          end

          if ptr == num_start
            k = start_amp
            while k < ptr
              bytes << string.byte_at(k)
              k = k + 1
            end
          else
            cp = 0_i64
            overflow = false
            k = num_start
            if is_hex
              while k < ptr
                unless overflow
                  val = hex_val(string.byte_at(k))
                  cp = (cp << 4) | val.to_i64
                  overflow = true if cp > 0x10FFFF
                end
                k = k + 1
              end
            else
              while k < ptr
                unless overflow
                  val = (string.byte_at(k) - 48_u8).to_i64
                  cp = (cp * 10) + val
                  overflow = true if cp > 0x10FFFF
                end
                k = k + 1
              end
            end

            if ptr < len && string.byte_at(ptr) == 59_u8 # ';'
              ptr = ptr + 1
            end

            if overflow
              append_codepoint(bytes, 0xFFFD)
            else
              append_codepoint(bytes, cp.to_i)
            end
          end
        else
          name_start = ptr
          while ptr < len
            b = string.byte_at(ptr)
            if (b >= 97_u8 && b <= 122_u8) || (b >= 65_u8 && b <= 90_u8) || (b >= 48_u8 && b <= 57_u8)
              ptr = ptr + 1
            else
              break
            end
          end

          if ptr == name_start
            bytes << 38_u8
          else
            n = ptr - name_start
            n = 31 if n > 31 # the longest HTML5 name has 31 characters
            found = false
            value = ""
            while n >= 2 && !found
              candidate = string[name_start, n]
              if mapped = named_entity(candidate)
                if legacy_name?(candidate) || (name_start + n < len && string.byte_at(name_start + n) == 59_u8)
                  value = mapped
                  found = true
                end
              end
              n = n - 1 unless found
            end

            if found
              ptr = name_start + n
              if ptr < len && string.byte_at(ptr) == 59_u8
                ptr = ptr + 1
              end
              i = 0
              while i < value.bytesize
                bytes << value.byte_at(i)
                i = i + 1
              end
            else
              k = start_amp
              while k < ptr
                bytes << string.byte_at(k)
                k = k + 1
              end
            end
          end
        end
      else
        bytes << string.byte_at(ptr)
        ptr = ptr + 1
      end
    end

    String.new(bytes.size) do |buf|
      buf.copy_from(bytes.to_unsafe, bytes.size)
    end
  end
end
'''

def main():
    example = f'{ENTITIES["ngE"]} {ENTITIES["copy"]}'
    tail = body_tail.replace("__UNESCAPE_EXAMPLE__", example)
    out = header + "\n".join(case_entries()) + "\n" + tail
    path = Path(__file__).resolve().parent.parent / "src" / "std" / "html5_entities.iyi"
    path.write_text(out, encoding="utf-8", newline="\n")
    print(f"wrote {path} ({len(out.splitlines())} lines, {len(out.encode('utf-8'))} bytes)")


if __name__ == "__main__":
    main()
