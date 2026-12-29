#!/usr/bin/env python3
"""Reads a program database the way std/debug's PdbReader does, to answer what a backtrace would print.

    pdb_lines.py PDB GUID_HEX SECTION OFFSET...

prints, for each section-relative offset, `name file:line`, and `-` where the reader finds nothing. The GUID is
checked against the PDB info stream first, as the reader does. Used by the gate of native backtraces, so that
the writer in compiler/native/obj/pdb.iyi is held to the reader's own walk on any host."""

import struct
import sys


def u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0] if 0 <= off and off + 4 <= len(buf) else 0


def u16(buf, off):
    return struct.unpack_from("<H", buf, off)[0] if 0 <= off and off + 2 <= len(buf) else 0


def cstr(buf, off, stop=None):
    stop = len(buf) if stop is None else stop
    end = off
    while end < stop and buf[end] != 0:
        end += 1
    return buf[off:end].decode("utf-8", "replace")


class Pdb:
    def __init__(self, data):
        self.data = data
        if data[:26] != b"Microsoft C/C++ MSF 7.00\r\n" or data[26:29] != b"\x1aDS":
            raise ValueError("not an MSF file")
        self.block = u32(data, 0x20)
        count = u32(data, 0x28)
        dir_bytes = u32(data, 0x2C)
        map_block = u32(data, 0x34)
        if self.block < 512 or count * self.block > len(data):
            raise ValueError("bad superblock")
        dir_blocks = (dir_bytes + self.block - 1) // self.block
        directory = bytearray()
        for k in range(dir_blocks):
            bn = u32(data, map_block * self.block + 4 * k)
            directory += data[bn * self.block:(bn + 1) * self.block]
        self.dir = bytes(directory[:dir_bytes])

    def stream(self, index):
        count = u32(self.dir, 0)
        if index >= count:
            return None
        sizes = [u32(self.dir, 4 + 4 * i) for i in range(count)]
        at = 4 + 4 * count
        for j in range(index):
            at += ((sizes[j] + self.block - 1) // self.block) * 4
        size = sizes[index]
        if size in (0, 0xFFFFFFFF):
            return b""
        out = bytearray()
        for k in range((size + self.block - 1) // self.block):
            bn = u32(self.dir, at + 4 * k)
            out += self.data[bn * self.block:(bn + 1) * self.block]
        return bytes(out[:size])


def names_stream_index(info):
    strings = 32
    at = strings + u32(info, 28)
    entries = u32(info, at)
    at += 8
    at += 4 + u32(info, at) * 4
    at += 4 + u32(info, at) * 4
    for i in range(entries):
        key = u32(info, at + 8 * i)
        if cstr(info, strings + key) == "/names":
            return u32(info, at + 8 * i + 4)
    return -1


def resolve(pdb, section, offset):
    dbi = pdb.stream(3)
    modi = u32(dbi, 24)
    contrib = u32(dbi, 28)
    if u32(dbi, 0) != 0xFFFFFFFF:
        return None
    at = 64 + modi
    stride = 32 if u32(dbi, at) == 0xF13151E4 else 28
    module = -1
    cursor = at + 4
    while cursor + stride <= at + contrib:
        if u16(dbi, cursor) == section:
            start = u32(dbi, cursor + 4)
            if start <= offset < start + u32(dbi, cursor + 8):
                module = u16(dbi, cursor + 16)
                break
        cursor += stride
    if module < 0:
        return None
    off = 64
    stop = 64 + modi
    record = -1
    i = 0
    while off + 64 <= stop:
        if i == module:
            record = off
            break
        name = len(cstr(dbi, off + 64, stop))
        obj = len(cstr(dbi, off + 64 + name + 1, stop))
        off += ((64 + name + 1 + obj + 1 + 3) // 4) * 4
        i += 1
    if record < 0:
        return None
    stream = u16(dbi, record + 34)
    if stream == 0xFFFF:
        return None
    sym_bytes = u32(dbi, record + 36)
    c11 = u32(dbi, record + 40)
    c13 = u32(dbi, record + 44)
    mod = pdb.stream(stream)
    c13_at = sym_bytes + c11
    info = pdb.stream(1)
    names = pdb.stream(names_stream_index(info))
    if u32(names, 0) != 0xEFFEEFFE:
        return None
    # the function
    name = ""
    cursor = 4
    while cursor + 4 <= sym_bytes:
        length = u16(mod, cursor)
        if length < 2 or cursor + 2 + length > sym_bytes:
            break
        kind = u16(mod, cursor + 2)
        if kind in (0x1110, 0x110F) and u16(mod, cursor + 36) == section:
            start = u32(mod, cursor + 32)
            if start <= offset < start + u32(mod, cursor + 16):
                name = cstr(mod, cursor + 39, cursor + 2 + length)
                break
        cursor += 2 + length
    # the line
    best = None
    cursor = c13_at
    stop = min(c13_at + c13, len(mod))
    checks = None
    while cursor + 8 <= stop:
        kind = u32(mod, cursor)
        length = u32(mod, cursor + 4)
        if length <= 0 or cursor + 8 + length > stop:
            break
        payload = cursor + 8
        if kind == 0xF4:
            checks = (payload, length)
        if kind == 0xF2 and u16(mod, payload + 4) == section:
            start = u32(mod, payload)
            if start <= offset < start + u32(mod, payload + 8):
                want = offset - start
                block = payload + 12
                block_stop = payload + length
                while block + 12 <= block_stop:
                    file_index = u32(mod, block)
                    lines = u32(mod, block + 4)
                    block_bytes = u32(mod, block + 8)
                    if block_bytes < 12 or block + block_bytes > block_stop:
                        break
                    for k in range(lines):
                        entry = block + 12 + 8 * k
                        delta = u32(mod, entry)
                        if delta <= want and (best is None or delta > best[0]):
                            best = (delta, u32(mod, entry + 4) & 0xFFFFFF, file_index)
                    block += block_bytes
        cursor = payload + ((length + 3) // 4) * 4
    if best is None or checks is None:
        return name, None
    at_name = u32(mod, checks[0] + best[2])
    return name, "%s:%d" % (cstr(names, 12 + at_name), best[1])


def main():
    pdb = Pdb(open(sys.argv[1], "rb").read())
    info = pdb.stream(1)
    if info[12:28].hex() != sys.argv[2].lower():
        print("guid mismatch: %s" % info[12:28].hex())
        sys.exit(1)
    section = int(sys.argv[3])
    for text in sys.argv[4:]:
        found = resolve(pdb, section, int(text, 0))
        if found is None:
            print("-")
        else:
            print("%s %s" % (found[0], found[1] or "-"))


if __name__ == "__main__":
    main()
