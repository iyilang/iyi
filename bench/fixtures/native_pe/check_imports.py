#!/usr/bin/env python3
"""The own PE linker's import table against the system's DLLs.

    python3 check_imports.py src/compiler/native/link/pe_imports.iyi [--where DLL | --propose NAMES.txt]

The linker binds an import to the DLL its table (pe_imports.iyi) names, and
reads no DLL and no import library to do it, so the table is a claim about
Windows. On a Windows host this reads the export directory of each DLL the
table names, from the system directory, and requires every name listed under
it to be exported there by name.

An export is either implemented in the DLL or forwarded: its address lies
inside the export directory, where the bytes are the name of another DLL's
export, and an image that imports it loads that other DLL too. A forwarded
name passes only when the table's `# MAY FORWARD TO` row under the DLL names
its target's DLL by prefix; any other forwarder fails the check, so an image
never comes to depend on a DLL the table did not say. The Windows build the
check ran on is printed, and each DLL's count of implemented and forwarded
names.

Exit 0 when all hold, 1 when one does not, and 2 when the table or a DLL
cannot be read (the check did not run).

--where DLL prints, for each name listed under one DLL, its export RVA beside
the export directory's range: the evidence for "implemented in the DLL".
--propose prints, for a file of candidate names, the table rows the system's
DLLs support: each name under the first DLL of the table that exports it.
"""
import os
import re
import struct
import sys


def read_table(path):
    """[(dll, [names], [forward targets])] in table order: each `# DLL name` row, the DLL-name prefixes of the
    `# MAY FORWARD TO` row under it, and the quoted names from there to the list's `end`."""
    table = []
    open_list = False
    for line in open(path, encoding="utf-8"):
        head = re.match(r"\s*# DLL (\S+)\s*$", line)
        told = re.match(r"\s*# MAY FORWARD TO (.*)$", line)
        if head:
            table.append((head.group(1), [], []))
            open_list = True
        elif told and table and open_list:
            table[-1][2].extend(told.group(1).split())
        elif line.strip() == "end":
            open_list = False
        elif table and open_list:
            table[-1][1].extend(re.findall(r'"([^"]+)"', line))
    return [row for row in table if row[1]]


def exports_of(path):
    """({name: (export RVA, forward target or None)}, (first, last) RVA of the export directory) of a PE image.

    An export whose address lies inside the export directory is not code or data: the bytes there are the
    string `DLL.name` the loader follows to another DLL. Such a name is a forwarder, and an image that imports
    it depends on that other DLL at load time."""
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

    def text(rva):
        start = offset(rva)
        return data[start:data.index(b"\0", start)].decode("latin-1")

    if export_rva == 0 or export_size == 0:
        return {}, (0, 0)
    at = offset(export_rva)
    count = struct.unpack_from("<I", data, at + 24)[0]
    functions_rva, names_rva, ordinals_rva = struct.unpack_from("<III", data, at + 28)
    functions, names, ordinals = offset(functions_rva), offset(names_rva), offset(ordinals_rva)
    exports = {}
    for i in range(count):
        index = struct.unpack_from("<H", data, ordinals + 2 * i)[0]
        address = struct.unpack_from("<I", data, functions + 4 * index)[0]
        forwarded = export_rva <= address < export_rva + export_size
        exports[text(struct.unpack_from("<I", data, names + 4 * i)[0])] = (address, text(address) if forwarded else None)
    return exports, (export_rva, export_rva + export_size - 1)


def windows_build():
    """The running Windows, as `major.minor.build.revision` where the registry states the revision."""
    version = sys.getwindowsversion()
    build = f"{version.major}.{version.minor}.{version.build}"
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows NT\CurrentVersion") as key:
            build += f".{winreg.QueryValueEx(key, 'UBR')[0]} ({winreg.QueryValueEx(key, 'ProductName')[0]})"
    except OSError:
        pass
    return build


def main():
    if len(sys.argv) not in (2, 4) or (len(sys.argv) == 4 and sys.argv[2] not in ("--propose", "--where")):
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
    directory = {}
    for dll, _names, _told in table:
        try:
            exports[dll], directory[dll] = exports_of(os.path.join(system, dll))
        except (OSError, ValueError, struct.error) as error:
            print(f"CHECK NOT RUN: {dll}: {error}")
            return 2
    if len(sys.argv) == 4 and sys.argv[2] == "--where":
        rows = [row for row in table if row[0] == sys.argv[3]]
        if not rows:
            print(f"CHECK NOT RUN: the table lists no {sys.argv[3]}")
            return 2
        dll, names, _told = rows[0]
        first, last = directory[dll]
        print(f"Windows build: {windows_build()}; {dll}'s export directory is RVA {first:#x} to {last:#x}")
        for name in names:
            if name not in exports[dll]:
                print(f"  {name}: not exported")
                continue
            address, target = exports[dll][name]
            print(f"  {name}: RVA {address:#x}, " + (f"inside the directory: a forwarder to {target}" if target else "outside the directory: implemented in the DLL"))
        return 0
    if len(sys.argv) == 4:
        left = [n for n in open(sys.argv[3], encoding="utf-8").read().split()]
        for dll, _names, _told in table:
            mine = sorted(n for n in set(left) if n in exports[dll])
            left = [n for n in left if n not in exports[dll]]
            print(f"# DLL {dll}")
            print(" ".join(f'"{n}",' for n in mine))
        return 0
    try:
        print(f"Windows build: {windows_build()}")
    except AttributeError:
        print("CHECK NOT RUN: this Python does not report a Windows version")
        return 2
    wrong = 0
    total = 0
    seen = {}
    for dll, names, told in table:
        forwarded = {}
        for name in names:
            total += 1
            if name in seen:
                print(f"decisive: {name} is listed under {seen[name]} and under {dll}")
                wrong += 1
            seen[name] = dll
            if name not in exports[dll]:
                print(f"decisive: {dll} does not export {name}")
                wrong += 1
                continue
            target = exports[dll][name][1]
            if target is None:
                continue
            owner = target.rsplit(".", 1)[0].lower()
            forwarded[owner] = forwarded.get(owner, 0) + 1
            if not any(owner.startswith(prefix.lower()) for prefix in told):
                print(f"decisive: {dll} forwards {name} to {target}, and the table's MAY FORWARD TO row does not name that DLL")
                wrong += 1
        here = len(names) - sum(forwarded.values())
        where = "".join(f", {count} forwarded to {owner}" for owner, count in sorted(forwarded.items()))
        print(f"{dll}: {len(names)} names, {here} implemented in the DLL{where}")
    if wrong:
        print(f"{wrong} of {total} table rows are not what this system's DLLs export")
        return 1
    print(f"import table: {total} names over {len(table)} DLLs match this system's export directories, forwarders included")
    return 0


if __name__ == "__main__":
    sys.exit(main())
