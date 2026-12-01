#!/usr/bin/env python3
"""Objects the native COFF reader must refuse, each for one stated reason.

    python3 malformed.py OUTDIR

Writes OUTDIR/sound.obj, a small x86_64 COFF object that is well formed: one
.text section of eight bytes with one relocation, its section symbol, a
function, and an undefined symbol with a long name. Then one copy per row
below, each with a single field changed, and OUTDIR/cases.tsv with a line
`FILE<TAB>WHAT<TAB>MESSAGE` per copy: what was changed, and the words the
reader's refusal must contain. The gate requires sound.obj to read and every
copy to be refused with its message, so a refusal is for the change made and
not for something else in the file.
"""
import pathlib
import struct
import sys

LONG = b"a_symbol_with_a_long_name"
SECTION = 20            # the one section header
DATA = 60               # its eight bytes
RELOC = 68              # its one relocation
SYMBOLS = 78            # four records: .text, its auxiliary record, f, the long name
STRINGS = SYMBOLS + 4 * 18


def symbol(name, value, section, kind, cls, aux):
    return name.ljust(8, b"\0") + struct.pack("<IhHBB", value, section, kind, cls, aux)


def sound(extra_symbols=b"", count=4):
    header = struct.pack("<HHIIIHH", 0x8664, 1, 0, SYMBOLS, count, 0, 0)
    section = b".text\0\0\0" + struct.pack("<IIIIIIHHI", 0, 0, 8, DATA, RELOC, 0, 1, 0, 0x60500020)
    data = bytes.fromhex("e800000000c39090")
    reloc = struct.pack("<IIH", 1, 3, 4)
    symbols = (symbol(b".text", 0, 1, 0, 3, 1)
               + struct.pack("<IHHIHB", 8, 1, 0, 0, 1, 0) + bytes(3)
               + symbol(b"f", 0, 1, 0x20, 2, 0)
               + struct.pack("<II", 0, 4) + struct.pack("<IhHBB", 0, 0, 0, 2, 0))
    strings = LONG + b"\0"
    return bytearray(header + section + data + reloc + symbols + extra_symbols + struct.pack("<I", 4 + len(strings)) + strings)


def put(fmt, at, *values):
    def change(data):
        struct.pack_into(fmt, data, at, *values)
        return data
    return change


def unterminated(data):
    # The string table's stated size stops one byte short of the name's NUL.
    struct.pack_into("<I", data, STRINGS, 4 + len(LONG))
    return data


def weak_to_auxiliary(_data):
    # A fifth and sixth record: a weak external whose fallback is record 1, the section's auxiliary record.
    weak = symbol(b"w", 0, 0, 0, 105, 1) + struct.pack("<II", 1, 1) + bytes(10)
    return sound(weak, 6)


def overflow_few(data):
    # The overflow flag with the count it requires, and a first record that counts 5 records.
    struct.pack_into("<H", data, SECTION + 32, 0xFFFF)
    struct.pack_into("<I", data, SECTION + 36, 0x61500020)
    struct.pack_into("<I", data, RELOC, 5)
    return data


LAST = SYMBOLS + 3 * 18  # the record of the long name
CASES = [
    ("zero_reloc_pointer", "a section that counts a relocation and points nowhere", put("<I", SECTION + 24, 0),
     "counts 1 relocations and names no place in the file for them"),
    ("zero_data_pointer", "a section that states bytes and points nowhere", put("<I", SECTION + 20, 0),
     "states 8 bytes and names no place in the file for them"),
    ("string_offset", "a symbol name at an offset past the string table", put("<I", LAST + 4, 0x10000),
     "a name lies outside the string table"),
    ("string_unterminated", "a symbol name that runs past the string table", unterminated,
     "a name is not NUL-terminated within the string table"),
    ("aux_overrun", "a last symbol that counts an auxiliary record", put("<B", LAST + 17, 1),
     "counts 1 auxiliary records, past the end of the symbol table"),
    ("weak_to_auxiliary", "a weak symbol that falls back to an auxiliary record", weak_to_auxiliary,
     "falls back to symbol 1, which is not a symbol of the object"),
    ("reloc_offset", "a relocation whose field runs past its section", put("<I", RELOC, 6),
     "applies at offset 6, past the section's 8 bytes"),
    ("reloc_symbol", "a relocation that names a symbol past the table", put("<I", RELOC + 4, 99),
     "names symbol 99, which is not a symbol of the object"),
    ("reloc_auxiliary", "a relocation that names an auxiliary record", put("<I", RELOC + 4, 1),
     "names symbol 1, which is not a symbol of the object"),
    ("overflow_flag", "the relocation-overflow flag with a count of 1", put("<I", SECTION + 36, 0x61500020),
     "sets the relocation-overflow flag with a count of 1, not 65535"),
    ("overflow_few", "the relocation-overflow flag with a first record that counts 5", overflow_few,
     "its first record counts 5 records, fewer than the 65536 the flag is for"),
    ("local_undefined", "an undefined symbol that is local", put("<B", LAST + 16, 3),
     "is undefined and local, which the model cannot state"),
    ("common", "a common symbol", put("<I", LAST + 8, 16),
     "is a common symbol, which the reader does not take"),
    ("symbol_section", "a symbol in a section the object does not have", put("<h", SYMBOLS + 2 * 18 + 12, 7),
     "has section number 7, and the object has 1 sections"),
    ("line_numbers", "a section with line numbers", put("<H", SECTION + 34, 2),
     "has line numbers, which the reader does not take"),
    ("virtual_size", "a section with a virtual size", put("<I", SECTION + 8, 8),
     "states a virtual size or address, which an object does not have"),
    ("optional_header", "a file header that counts an optional header", put("<H", 16, 240),
     "has an optional header, so it is an image and not an object"),
    ("storage_class", "a symbol of a storage class with no reading", put("<B", LAST + 16, 104),
     "has storage class 104, which the reader does not take"),
]


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    (out / "sound.obj").write_bytes(sound())
    rows = []
    for name, what, change, message in CASES:
        (out / f"{name}.obj").write_bytes(change(sound()))
        rows.append(f"{name}.obj\t{what}\t{message}\n")
    (out / "cases.tsv").write_text("".join(rows), encoding="utf-8", newline="\n")
    print(f"{len(rows)} malformed copies of a sound object written")
    return 0


if __name__ == "__main__":
    sys.exit(main())
