#!/usr/bin/env python3
"""Structural inspection of an executable the own PE linker wrote.

    python3 check_pe.py IMAGE [--expect-tls] [--stub] [--summary] [--table pe_imports.iyi] [--imports N]
                              [--input OBJECT]... [--u32-after TEXT=N]... [--u64-after TEXT=N]...
                              [--holds BYTExCOUNT]... [--lacks BYTExCOUNT]... [--entry-code HEX]
    python3 check_pe.py --from-readobj READOBJ.txt

It reads the image with nothing but `struct` and requires what
src/compiler/native/link/pe_exe.iyi states about its output:

  * the headers: MZ and the PE signature at 0x80, x86_64, PE32+, console
    subsystem, image base 0x140000000, 4 KiB section and 512-byte file
    alignment, the DYNAMIC_BASE/HIGH_ENTROPY_VA/NX_COMPAT flags, an 8 MiB stack
    reserve, operating system and subsystem version 6.0, image version 0.0,
    and a zero time stamp and checksum;
  * the section table: the names in the linker's order with its flags, each
    on its page and its file block, back to back in memory and in the file,
    with SizeOfImage, SizeOfHeaders, SizeOfCode, SizeOfInitializedData (the
    file bytes of every section but .text), SizeOfUninitializedData (zero:
    the zero-filled data is the tail of .data) and the file's length agreeing;
  * the entry point in .text;
  * the imports: every DLL one of the floor, the lookup and address tables
    equal, every import by name, and (with --table) each name listed under
    that DLL in the linker's table and in the table's order. An image with
    an .idata section has an import directory, and with --imports N, the
    count the linker itself reported, it imports exactly N names: a
    directory written to the wrong slot is not read as "no imports";
  * the thunks: the last eight bytes of .text per import are `jmp [slot]`,
    the k-th reaching the k-th slot of the address table;
  * the base relocations: blocks by ascending page, DIR64 entries ascending
    within one, each site holding an address inside the image, and no aligned
    word of .rdata, .data or .tls that holds such an address left out, the
    image base itself included;
  * the function table: 12-byte entries sorted by address, each a range of
    .text with its unwind data in .rdata, none overlapping the next;
  * the TLS directory (required with --expect-tls): the template is the .tls
    section, the index word lies in .data, its addresses are relocated, and
    (with --input, once per object linked) the alignment it states is the
    largest alignment of a .tls section among those objects, read here from
    their section headers.

--u32-after and --u64-after name a field by the text that precedes it, which
must occur once in the image, and require the field's value; --holds and
--lacks require a run of COUNT bytes of value BYTE to be, or not to be, in
.rdata. The gate's fixture objects are built around these.

--entry-code requires the bytes at the entry point to begin with HEX: a PE image names no symbol, so the code
a program is entered at is told by its first instructions (the start code's `and rsp, -16; sub rsp, 32; call`).

Exit 0 when all hold. Exit 1 with one `decisive:` line per failure. Exit 2
with `CHECK NOT RUN` when the file cannot be read as a PE image at all.
--summary also prints the sections, each DLL's import count, the number of
relocated sites and the entry point, and `--from-readobj FILE` prints the
same lines from the output of `llvm-readobj --file-headers --sections
--coff-imports --coff-basereloc`, so a gate can compare the two readings.

--stub requires the image to be the hand-assembled program `obj_coff stub`
writes, alone or with fixture objects behind it: its entry is the first byte
of .text and holds that program's first instructions, its four calls reach
the thunks of GetStdHandle, WriteFile and ExitProcess of kernel32.dll and of
fflush of ucrtbase.dll, each found by name, and its `lea` reaches the
message. That is the one program whose every relocated field is known here.
"""
import re
import struct
import sys

IMAGE_BASE = 0x140000000
FLOOR = ["kernel32.dll", "ucrtbase.dll", "advapi32.dll", "ws2_32.dll", "crypt32.dll", "iphlpapi.dll"]
ORDER = [".text", ".rdata", ".data", ".pdata", ".idata", ".tls", ".reloc"]
FLAGS = {".text": 0x60000020, ".rdata": 0x40000040, ".data": 0xC0000040, ".pdata": 0x40000040,
         ".idata": 0x40000040, ".tls": 0xC0000040, ".reloc": 0x42000040}


def align(value, to):
    return (value + to - 1) // to * to


class Image:
    def __init__(self, data):
        self.data = data
        self.problems = []
        if len(data) < 0x200 or data[:2] != b"MZ":
            raise ValueError("the file does not start with a DOS header")
        self.pe = struct.unpack_from("<I", data, 0x3C)[0]
        if data[self.pe:self.pe + 4] != b"PE\0\0":
            raise ValueError("the file has no PE signature where its DOS header points")
        (self.machine, self.nsec, self.stamp, self.symtab, self.nsym, self.optsize,
         self.characteristics) = struct.unpack_from("<HHIIIHH", data, self.pe + 4)
        self.opt = self.pe + 24
        if struct.unpack_from("<H", data, self.opt)[0] != 0x20B:
            raise ValueError("the optional header is not PE32+")
        self.sections = []
        for i in range(self.nsec):
            at = self.opt + self.optsize + 40 * i
            name = data[at:at + 8].rstrip(b"\0").decode("latin-1")
            vsize, vaddr, rawsize, rawptr = struct.unpack_from("<IIII", data, at + 8)
            flags = struct.unpack_from("<I", data, at + 36)[0]
            self.sections.append({"name": name, "vsize": vsize, "va": vaddr, "rawsize": rawsize, "raw": rawptr, "flags": flags})
        self.dirs = [struct.unpack_from("<II", data, self.opt + 112 + 8 * i) for i in range(16)]

    def bad(self, message):
        self.problems.append(message)

    def want(self, what, got, expected):
        if got != expected:
            self.bad(f"{what} is {got:#x}, not {expected:#x}")

    def section(self, name):
        for sec in self.sections:
            if sec["name"] == name:
                return sec
        return None

    def section_of(self, rva):
        for sec in self.sections:
            if sec["va"] <= rva < sec["va"] + max(sec["vsize"], 1):
                return sec
        return None

    def offset(self, rva):
        sec = self.section_of(rva)
        if sec is None or rva - sec["va"] >= sec["rawsize"]:
            raise ValueError(f"RVA {rva:#x} is not held by the file")
        return sec["raw"] + rva - sec["va"]

    def u(self, fmt, rva):
        return struct.unpack_from(fmt, self.data, self.offset(rva))[0]

    def text_at(self, rva):
        start = self.offset(rva)
        return self.data[start:self.data.index(b"\0", start)].decode("latin-1")

    def opt_u(self, fmt, at):
        return struct.unpack_from(fmt, self.data, self.opt + at)[0]

    # ---- headers and sections

    def check_headers(self):
        self.want("e_lfanew", self.pe, 0x80)
        self.want("Machine", self.machine, 0x8664)
        self.want("TimeDateStamp", self.stamp, 0)
        self.want("the file header's Characteristics", self.characteristics, 0x22)
        self.want("SizeOfOptionalHeader", self.optsize, 240)
        if self.symtab or self.nsym:
            self.bad("the image carries a COFF symbol table")
        self.want("ImageBase", self.opt_u("<Q", 24), IMAGE_BASE)
        self.want("SectionAlignment", self.opt_u("<I", 32), 0x1000)
        self.want("FileAlignment", self.opt_u("<I", 36), 0x200)
        self.want("CheckSum", self.opt_u("<I", 64), 0)
        for what, at, expected in (("MajorOperatingSystemVersion", 40, 6), ("MinorOperatingSystemVersion", 42, 0),
                                   ("MajorImageVersion", 44, 0), ("MinorImageVersion", 46, 0),
                                   ("MajorSubsystemVersion", 48, 6), ("MinorSubsystemVersion", 50, 0)):
            self.want(what, self.opt_u("<H", at), expected)
        self.want("Win32VersionValue", self.opt_u("<I", 52), 0)
        self.want("Subsystem", self.opt_u("<H", 68), 3)
        self.want("DllCharacteristics", self.opt_u("<H", 70), 0x8160)
        self.want("SizeOfStackReserve", self.opt_u("<Q", 72), 0x800000)
        self.want("NumberOfRvaAndSizes", self.opt_u("<I", 108), 16)

    def check_sections(self):
        names = [sec["name"] for sec in self.sections]
        if names != [name for name in ORDER if name in names] or ".text" not in names or names[-1] != ".reloc":
            self.bad(f"the sections are {' '.join(names)}, not the linker's order ending in .reloc")
            return
        headers = self.opt_u("<I", 60)
        self.want("SizeOfHeaders", headers, align(self.opt + self.optsize + 40 * self.nsec, 0x200))
        va, raw = align(headers, 0x1000), headers
        for sec in self.sections:
            name = sec["name"]
            self.want(f"{name}'s Characteristics", sec["flags"], FLAGS[name])
            self.want(f"{name}'s VirtualAddress", sec["va"], va)
            self.want(f"{name}'s PointerToRawData", sec["raw"], raw)
            if sec["raw"] % 0x200 or sec["rawsize"] % 0x200:
                self.bad(f"{name} is not on the file's 512-byte blocks (offset {sec['raw']:#x}, size {sec['rawsize']:#x})")
            if sec["vsize"] == 0:
                self.bad(f"{name} is empty")
            if name != ".data" and sec["rawsize"] != align(sec["vsize"], 0x200):
                self.bad(f"{name} holds {sec['rawsize']:#x} bytes in the file for {sec['vsize']:#x} in memory")
            if name == ".data" and sec["rawsize"] > align(sec["vsize"], 0x200):
                self.bad(".data holds more bytes in the file than in memory")
            va = align(sec["va"] + sec["vsize"], 0x1000)
            raw = sec["raw"] + sec["rawsize"]
        self.want("SizeOfImage", self.opt_u("<I", 56), va)
        self.want("the file's length", len(self.data), raw)
        text = self.section(".text")
        self.want("BaseOfCode", self.opt_u("<I", 20), text["va"])
        self.want("SizeOfCode", self.opt_u("<I", 4), text["rawsize"])
        self.want("SizeOfInitializedData", self.opt_u("<I", 8), sum(sec["rawsize"] for sec in self.sections if sec["name"] != ".text"))
        self.want("SizeOfUninitializedData", self.opt_u("<I", 12), 0)
        entry = self.opt_u("<I", 16)
        if not text["va"] <= entry < text["va"] + text["vsize"]:
            self.bad(f"the entry point {entry:#x} is not in .text")

    # ---- imports and thunks

    def read_imports(self):
        """[(dll, [(name, slot rva)])], or [] when the image imports nothing."""
        rva, size = self.dirs[1]
        out = []
        idata = self.section(".idata")
        if rva == 0:
            if idata is not None:
                self.bad("the image has an .idata section and its import directory entry is empty")
            return out
        if idata is None or not (idata["va"] <= rva and rva + size <= idata["va"] + idata["vsize"]):
            self.bad("the import directory is not in .idata")
            return out
        at = rva
        while True:
            ilt, stamp, chain, name, iat = struct.unpack_from("<IIIII", self.data, self.offset(at))
            if not (ilt or name or iat):
                break
            if stamp or chain:
                self.bad("an import directory entry is bound or forwarded")
            names = []
            k = 0
            while True:
                lookup, slot = self.u("<Q", ilt + 8 * k), self.u("<Q", iat + 8 * k)
                if lookup != slot:
                    self.bad(f"lookup entry {k} of {self.text_at(name)} is {lookup:#x} and its address entry {slot:#x}")
                if lookup == 0:
                    break
                if lookup >> 63:
                    self.bad(f"entry {k} of {self.text_at(name)} imports by ordinal")
                    break
                names.append((self.text_at(lookup + 2), iat + 8 * k))
                k += 1
            out.append((self.text_at(name), names))
            at += 20
        self.want("the import directory's size", size, 20 * (len(out) + 1))
        return out

    def check_imports(self, imports, table, reported):
        slots = [slot for _dll, names in imports for _name, slot in names]
        if reported is not None and reported != len(slots):
            self.bad(f"the image imports {len(slots)} names, and the linker reported {reported}")
        if imports:
            iat_rva, iat_size = self.dirs[12]
            self.want("the address table's RVA", iat_rva, imports[0][1][0][1] if imports[0][1] else 0)
            self.want("the address table's size", iat_size, 8 * (len(slots) + len(imports)))
        last = -1
        for dll, names in imports:
            if dll not in FLOOR:
                self.bad(f"the image imports from {dll}, which is not a DLL of the floor")
                continue
            if FLOOR.index(dll) <= last:
                self.bad(f"{dll} is out of the floor's order in the import directory")
            last = FLOOR.index(dll)
            if not names:
                self.bad(f"{dll} is listed with no import")
            if table is not None:
                listed = table.get(dll, [])
                position = -1
                for name, _slot in names:
                    if name not in listed:
                        self.bad(f"{dll}!{name} is imported and the linker's table does not list it")
                    elif listed.index(name) <= position:
                        self.bad(f"{dll}!{name} is out of the table's order")
                    else:
                        position = listed.index(name)
        text = self.section(".text")
        end = text["va"] + text["vsize"]
        first = end - 8 * len(slots)
        for k, slot in enumerate(slots):
            here = first + 8 * k
            code = self.data[self.offset(here):self.offset(here) + 8]
            if code[:2] != b"\xff\x25" or code[6:] != b"\xcc\xcc":
                self.bad(f"the thunk of import {k} at {here:#x} is not `jmp [rip + d]`")
                continue
            target = here + 6 + struct.unpack_from("<i", code, 2)[0]
            if target != slot:
                self.bad(f"the thunk of import {k} at {here:#x} reaches {target:#x}, and its slot is {slot:#x}")
        return slots

    # ---- base relocations

    def read_base_relocations(self):
        rva, size = self.dirs[5]
        reloc = self.section(".reloc")
        if reloc is None or rva != reloc["va"] or size != reloc["vsize"]:
            self.bad("the base relocation directory is not the .reloc section")
            return []
        sites = []
        at, end, last_page = rva, rva + size, -1
        while at < end:
            page, block = struct.unpack_from("<II", self.data, self.offset(at))
            if block < 8 or block % 4 or at + block > end:
                self.bad(f"the base relocation block at {at:#x} has size {block}")
                break
            if page % 0x1000 or page <= last_page:
                if not (page == 0 and last_page == -1 and block == 12 and size == 12):
                    self.bad(f"the base relocation block at {at:#x} names page {page:#x} after {last_page:#x}")
            last_page = page
            count = (block - 8) // 2
            previous = -1
            for k in range(count):
                entry = self.u("<H", at + 8 + 2 * k)
                kind, low = entry >> 12, entry & 0xFFF
                if kind == 0:
                    if k != count - 1 and not (page == 0 and size == 12):
                        self.bad(f"the block of page {page:#x} has a padding entry before its end")
                    continue
                if kind != 10:
                    self.bad(f"the block of page {page:#x} has an entry of type {kind}")
                    continue
                if low <= previous:
                    self.bad(f"the block of page {page:#x} is not in address order")
                previous = low
                sites.append(page + low)
            at += block
        return sites

    def check_base_relocations(self, sites):
        image_end = IMAGE_BASE + self.opt_u("<I", 56)
        known = set(sites)
        for site in sites:
            sec = self.section_of(site)
            if sec is None or sec["name"] in (".text", ".reloc", ".idata") or site + 8 > sec["va"] + sec["rawsize"]:
                self.bad(f"the relocated site {site:#x} is not eight bytes of initialized data")
                continue
            value = self.u("<Q", site)
            if not IMAGE_BASE <= value < image_end:
                self.bad(f"the relocated site {site:#x} holds {value:#x}, which is not an address in the image")
        for name in (".rdata", ".data", ".tls"):
            sec = self.section(name)
            if sec is None:
                continue
            held = min(sec["rawsize"], sec["vsize"])
            for k in range(0, held - 7, 8):
                value = struct.unpack_from("<Q", self.data, sec["raw"] + k)[0]
                if IMAGE_BASE <= value < image_end and sec["va"] + k not in known:
                    self.bad(f"{name} holds the image address {value:#x} at {sec['va'] + k:#x} with no base relocation")

    # ---- function table and TLS

    def check_function_table(self):
        rva, size = self.dirs[3]
        pdata = self.section(".pdata")
        if pdata is None:
            if rva or size:
                self.bad("the exception directory names a table and the image has no .pdata")
            return
        if rva != pdata["va"] or size != pdata["vsize"] or size % 12:
            self.bad("the exception directory is not the whole .pdata section in 12-byte entries")
            return
        text, rdata = self.section(".text"), self.section(".rdata")
        previous_end = 0
        base = pdata["raw"]
        for k in range(size // 12):
            begin, end, unwind = struct.unpack_from("<III", self.data, base + 12 * k)
            if begin < previous_end:
                self.bad(f"function table entry {k} starts at {begin:#x}, before the end {previous_end:#x} of the entry ahead of it")
                return
            if not (text["va"] <= begin < end <= text["va"] + text["vsize"]):
                self.bad(f"function table entry {k} covers {begin:#x} to {end:#x}, which is not a range of .text")
                return
            if rdata is None or not (rdata["va"] <= unwind < rdata["va"] + rdata["vsize"]):
                self.bad(f"function table entry {k} has its unwind data at {unwind:#x}, outside .rdata")
                return
            previous_end = end

    def check_tls(self, expect, sites, alignment):
        rva, size = self.dirs[9]
        tls = self.section(".tls")
        if rva == 0:
            if expect or tls is not None:
                self.bad("the image has no TLS directory")
            return
        rdata, data = self.section(".rdata"), self.section(".data")
        if size != 40 or rdata is None or not (rdata["va"] <= rva and rva + 40 <= rdata["va"] + rdata["vsize"]):
            self.bad("the TLS directory is not 40 bytes of .rdata")
            return
        start, end, index, callbacks = struct.unpack_from("<QQQQ", self.data, self.offset(rva))
        fill, characteristics = struct.unpack_from("<II", self.data, self.offset(rva) + 32)
        if tls is None or start != IMAGE_BASE + tls["va"] or end != start + tls["vsize"]:
            self.bad(f"the TLS template {start:#x} to {end:#x} is not the .tls section")
        if data is None or not (IMAGE_BASE + data["va"] <= index and index + 4 <= IMAGE_BASE + data["va"] + data["vsize"]):
            self.bad(f"the TLS index word {index:#x} is not in .data")
        if callbacks or fill:
            self.bad("the TLS directory names callbacks or zero fill")
        if not 1 <= (characteristics >> 20) & 0xF <= 14 or characteristics & ~0xF00000:
            self.bad(f"the TLS directory's Characteristics {characteristics:#x} do not state an alignment")
        elif alignment is not None and 1 << ((characteristics >> 20 & 0xF) - 1) != alignment:
            self.bad(f"the TLS directory states an alignment of {1 << ((characteristics >> 20 & 0xF) - 1)}, and the largest .tls section of the objects linked is aligned to {alignment}")
        for k in (0, 8, 16):
            if rva + k not in sites:
                self.bad(f"the TLS directory's address at {rva + k:#x} has no base relocation")


    # ---- fields and runs the gate's fixture objects are built around

    def held(self):
        """The file bytes of every section, as (section, bytes)."""
        return [(sec, self.data[sec["raw"]:sec["raw"] + min(sec["rawsize"], sec["vsize"])]) for sec in self.sections]

    def check_field(self, spec, width):
        text, _, value = spec.rpartition("=")
        marker = text.encode("latin-1")
        places = [(sec, at) for sec, data in self.held() for at in range(len(data)) if data.startswith(marker, at)]
        if len(places) != 1:
            self.bad(f"the text {text} occurs {len(places)} times in the image, not once")
            return
        sec, at = places[0]
        start = sec["raw"] + at + len(marker)
        found = int.from_bytes(self.data[start:start + width], "little")
        if found != int(value, 0):
            self.bad(f"the field after {text} holds {found:#x}, not {int(value, 0):#x}")

    def check_run(self, spec, wanted):
        byte, _, count = spec.partition("x")
        run = bytes([int(byte)]) * int(count)
        rdata = self.section(".rdata")
        data = b"" if rdata is None else self.data[rdata["raw"]:rdata["raw"] + rdata["rawsize"]]
        if (run in data) != wanted:
            self.bad(f".rdata {'does not hold' if wanted else 'holds'} {count} bytes of {int(byte):#x}")

    def check_entry_code(self, wanted):
        entry = self.opt_u("<I", 16)
        code = bytes.fromhex(wanted)
        found = self.data[self.offset(entry):self.offset(entry) + len(code)]
        if found != code:
            self.bad(f"the entry point {entry:#x} begins with {found.hex()}, not {code.hex()}")


STUB_MESSAGE = b"hand-assembled COFF, linked by iyi\n"
STUB_CALLS = [(0x09, "GetStdHandle", "kernel32.dll"), (0x2C, "WriteFile", "kernel32.dll"),
              (0x36, "fflush", "ucrtbase.dll"), (0x40, "ExitProcess", "kernel32.dll")]


def check_stub(image, imports):
    text = image.section(".text")
    entry = image.opt_u("<I", 16)
    if entry != text["va"]:
        image.bad(f"the entry point is {entry:#x}, and the stub's first instruction is at {text['va']:#x}")
        return
    code = image.data[image.offset(entry):image.offset(entry) + 70]
    if code[:9] != bytes.fromhex("4883ec38b9f5ffffff"):
        image.bad("the entry point does not hold the stub's first instructions")
        return
    names = [(name, dll) for dll, listed in imports for name, _slot in listed]
    first = text["va"] + text["vsize"] - 8 * len(names)
    for at, name, dll in STUB_CALLS:
        target = entry + at + 5 + struct.unpack_from("<i", code, at + 1)[0]
        if code[at] != 0xE8 or (name, dll) not in names or target != first + 8 * names.index((name, dll)):
            image.bad(f"the call at {entry + at:#x} reaches {target:#x}, which is not the thunk of {dll}'s {name}")
    target = entry + 0x18 + struct.unpack_from("<i", code, 0x14)[0]
    try:
        found = image.data[image.offset(target):image.offset(target) + len(STUB_MESSAGE)]
    except ValueError:
        found = b""
    if found != STUB_MESSAGE:
        image.bad(f"the lea at {entry + 0x11:#x} reaches {target:#x}, which does not hold the message")


def from_readobj(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    names = re.findall(r"^    Name: (\S+) \(", text, re.M)
    print("sections " + " ".join(names))
    for block in re.findall(r"^Import \{\n(.*?)^\}", text, re.M | re.S):
        # A backslash inside an f-string's braces is a SyntaxError before Python 3.12 (macOS ships 3.9.6).
        dll = re.search(r"Name: (\S+)", block).group(1)
        print(f"import {dll} {len(re.findall(r'^  Symbol: ', block, re.M))}")
    print(f"basereloc {len(re.findall(r'Type: DIR64', text))}")
    print(f"entry {int(re.search(r'AddressOfEntryPoint: (0x[0-9A-Fa-f]+)', text).group(1), 0):#x}")
    return 0


def tls_alignment(paths):
    """The largest alignment a .tls section states among COFF objects, from their section headers; None without one."""
    largest = None
    for path in paths:
        data = open(path, "rb").read()
        count = struct.unpack_from("<H", data, 2)[0]
        for i in range(count):
            at = 20 + 40 * i
            name = data[at:at + 8].rstrip(b"\0")
            if name != b".tls" and not name.startswith(b".tls$"):
                continue
            nibble = struct.unpack_from("<I", data, at + 36)[0] >> 20 & 0xF
            largest = max(largest or 1, 1 << (nibble - 1) if nibble else 1)
    return largest


def read_table(path):
    """{dll: [names]} from pe_imports.iyi: each `# DLL name` row and the quoted names up to the list's `end`."""
    table, current = {}, None
    for line in open(path, encoding="utf-8"):
        head = re.match(r"\s*# DLL (\S+)\s*$", line)
        if head:
            current = table.setdefault(head.group(1), [])
        elif line.strip() == "end":
            current = None
        elif current is not None:
            current.extend(re.findall(r'"([^"]+)"', line))
    return table


VALUED = ("--table", "--imports", "--input", "--u32-after", "--u64-after", "--holds", "--lacks", "--entry-code")
PLAIN = ("--expect-tls", "--summary", "--stub")


def main():
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == "--from-readobj":
        try:
            return from_readobj(args[1])
        except (OSError, AttributeError) as error:
            print(f"CHECK NOT RUN: {args[1]}: {error}")
            return 2
    options = {name: [] for name in VALUED}
    flags = set()
    paths = []
    at = 0
    while at < len(args):
        if args[at] in VALUED and at + 1 < len(args):
            options[args[at]].append(args[at + 1])
            at += 2
        elif args[at] in PLAIN:
            flags.add(args[at])
            at += 1
        elif not args[at].startswith("--"):
            paths.append(args[at])
            at += 1
        else:
            print(__doc__, file=sys.stderr)
            return 2
    if len(paths) != 1 or len(options["--table"]) > 1 or len(options["--imports"]) > 1:
        print(__doc__, file=sys.stderr)
        return 2
    table = reported = alignment = None
    try:
        if options["--table"]:
            table = read_table(options["--table"][0])
            if not table:
                print(f"CHECK NOT RUN: {options['--table'][0]} holds no `# DLL name` rows")
                return 2
        if options["--imports"]:
            reported = int(options["--imports"][0])
        if options["--input"]:
            alignment = tls_alignment(options["--input"])
        image = Image(open(paths[0], "rb").read())
    except (OSError, ValueError, struct.error) as error:
        print(f"CHECK NOT RUN: {paths[0]}: {error}")
        return 2
    imports, sites = [], []
    try:
        image.check_headers()
        image.check_sections()
        if not image.problems:
            imports = image.read_imports()
            image.check_imports(imports, table, reported)
            sites = image.read_base_relocations()
            image.check_base_relocations(sites)
            image.check_function_table()
            image.check_tls("--expect-tls" in flags, set(sites), alignment)
            for wanted in options["--entry-code"]:
                image.check_entry_code(wanted)
            if "--stub" in flags:
                check_stub(image, imports)
            for spec in options["--u32-after"]:
                image.check_field(spec, 4)
            for spec in options["--u64-after"]:
                image.check_field(spec, 8)
            for spec in options["--holds"]:
                image.check_run(spec, True)
            for spec in options["--lacks"]:
                image.check_run(spec, False)
    except (ValueError, struct.error, IndexError) as error:
        image.bad(f"the image cannot be followed: {error}")
    for problem in image.problems:
        print(f"decisive: {problem}")
    if image.problems:
        print(f"{paths[0]}: {len(image.problems)} structural problem(s)")
        return 1
    if "--summary" in flags:
        print("sections " + " ".join(sec["name"] for sec in image.sections))
        for dll, names in imports:
            print(f"import {dll} {len(names)}")
        print(f"basereloc {len(sites)}")
        print(f"entry {image.opt_u('<I', 16):#x}")
    print(f"{paths[0]}: {len(image.sections)} sections, {sum(len(n) for _d, n in imports)} imports from {len(imports)} DLLs, {len(sites)} base relocations: structure holds")
    return 0


if __name__ == "__main__":
    sys.exit(main())
