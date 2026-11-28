#!/usr/bin/env python3
"""The own PE linker's import table against the system's DLLs.

    python3 check_imports.py src/compiler/native/link/pe_imports.iyi [--propose NAMES.txt]

The linker binds an import to the DLL its table (pe_imports.iyi) names, and
reads no DLL and no import library to do it, so the table is a claim about
Windows. On a Windows host this reads the export directory of each DLL the
table names, from the system directory, and requires every name listed under
it to be exported there by name. Exit 0 when all are, 1 when one is not, and
2 when the table or a DLL cannot be read (the check did not run).

--propose prints, for a file of candidate names, the table rows the system's
DLLs support: each name under the first DLL of the table that exports it.
"""
import os
import re
import struct
import sys


def read_table(path):
    """[(dll, [names])] in table order: each `# DLL name` row and the quoted names from it to the list's closing bracket."""
    table = []
    open_list = False
    for line in open(path, encoding="utf-8"):
        head = re.match(r"\s*# DLL (\S+)\s*$", line)
        if head:
            table.append((head.group(1), []))
            open_list = True
            continue
        if line.strip() == "]":
            open_list = False
        elif table and open_list:
            table[-1][1].extend(re.findall(r'"([^"]+)"', line))
    return [(dll, names) for dll, names in table if names]


def exports_of(path):
    """The names a PE32+ image exports."""
    data = open(path, "rb").read()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise ValueError(f"{path} is not a PE image")
    nsec, optsize = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    opt = pe + 24
    magic = struct.unpack_from("<H", data, opt)[0]
    dirs = opt + (112 if magic == 0x20B else 96)
    export_rva, export_size = struct.unpack_from("<II", data, dirs)
    sections = []
    for i in range(nsec):
        at = opt + optsize + 40 * i
        vsize, vaddr, rawsize, rawptr = struct.unpack_from("<IIII", data, at + 8)
        sections.append((vaddr, max(vsize, rawsize), rawptr))

    def offset(rva):
        for vaddr, size, rawptr in sections:
            if vaddr <= rva < vaddr + size:
                return rva - vaddr + rawptr
        raise ValueError(f"{path}: RVA {rva:#x} lies in no section")

    if export_rva == 0 or export_size == 0:
        return set()
    at = offset(export_rva)
    count, names_rva = struct.unpack_from("<I", data, at + 24)[0], struct.unpack_from("<I", data, at + 32)[0]
    names = set()
    table = offset(names_rva)
    for i in range(count):
        start = offset(struct.unpack_from("<I", data, table + 4 * i)[0])
        names.add(data[start:data.index(b"\0", start)].decode("latin-1"))
    return names


def main():
    if len(sys.argv) not in (2, 4) or (len(sys.argv) == 4 and sys.argv[2] != "--propose"):
        print(__doc__, file=sys.stderr)
        return 2
    try:
        table = read_table(sys.argv[1])
    except OSError as error:
        print(f"CHECK NOT RUN: {error}")
        return 2
    if not table:
        print(f"CHECK NOT RUN: {sys.argv[1]} holds no `# DLL name` rows")
        return 2
    system = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), "System32")
    exports = {}
    for dll, _ in table:
        try:
            exports[dll] = exports_of(os.path.join(system, dll))
        except (OSError, ValueError, struct.error) as error:
            print(f"CHECK NOT RUN: {dll}: {error}")
            return 2
    if len(sys.argv) == 4:
        left = [n for n in open(sys.argv[3], encoding="utf-8").read().split()]
        for dll, _ in table:
            mine = sorted(n for n in set(left) if n in exports[dll])
            left = [n for n in left if n not in exports[dll]]
            print(f"# DLL {dll}")
            print(" ".join(f'"{n}",' for n in mine))
        return 0
    missing = 0
    total = 0
    seen = {}
    for dll, names in table:
        for name in names:
            total += 1
            if name in seen:
                print(f"decisive: {name} is listed under {seen[name]} and under {dll}")
                missing += 1
            seen[name] = dll
            if name not in exports[dll]:
                print(f"decisive: {dll} does not export {name}")
                missing += 1
    for dll, names in table:
        print(f"{dll}: {len(names)} names, all exported by name" if not missing else f"{dll}: {len(names)} names")
    if missing:
        print(f"{missing} of {total} table rows are not what this system's DLLs export")
        return 1
    print(f"import table: {total} names over {len(table)} DLLs match this system's export directories")
    return 0


if __name__ == "__main__":
    sys.exit(main())
