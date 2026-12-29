#!/usr/bin/env python3
"""Runs a program in a terminal of its own and prints what the terminal shows: a pseudo console on Windows, a pty elsewhere.
A letter's colours are written before it, as `[31;1]`; a line that was written over is shown as it was left.

    console.py [--keys TEXT [--after SAID]] PROGRAM ARGUMENT...

TEXT is typed when the program has said SAID, or after a second, with \\r, \\x03 and the like read as Python reads them. Ends with the program's status."""
import os
import re
import sys
import threading
import time


def type_when(said, after, typed):
    """Calls *typed* when *after* is in *said*, a list of what has come, or after a second when it names nothing."""
    began = time.monotonic()
    while time.monotonic() - began < (60 if after else 1) and not (after and after in b"".join(said)):
        time.sleep(0.02)
    typed()


def windows(command, keys, after):
    import ctypes
    import subprocess
    from ctypes import wintypes
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)

    class Startup(ctypes.Structure):
        _fields_ = [("cb", wintypes.DWORD), ("reserved", wintypes.LPWSTR), ("desktop", wintypes.LPWSTR), ("title", wintypes.LPWSTR)] + \
                   [(name, wintypes.DWORD) for name in ("x", "y", "width", "height", "columns", "rows", "fill", "flags")] + \
                   [("show", wintypes.WORD), ("size2", wintypes.WORD), ("reserved2", ctypes.c_void_p), ("stdin", wintypes.HANDLE),
                    ("stdout", wintypes.HANDLE), ("stderr", wintypes.HANDLE), ("attributes", ctypes.c_void_p)]

    class Made(ctypes.Structure):
        _fields_ = [("process", wintypes.HANDLE), ("thread", wintypes.HANDLE), ("pid", wintypes.DWORD), ("tid", wintypes.DWORD)]

    def right(answer):
        if not answer:
            raise ctypes.WinError(ctypes.get_last_error())
    in_read, in_write, out_read, out_write = (wintypes.HANDLE() for _ in range(4))
    right(kernel.CreatePipe(ctypes.byref(in_read), ctypes.byref(in_write), None, 0))
    right(kernel.CreatePipe(ctypes.byref(out_read), ctypes.byref(out_write), None, 0))
    console = ctypes.c_void_p()
    kernel.CreatePseudoConsole.argtypes = [wintypes.DWORD, wintypes.HANDLE, wintypes.HANDLE, wintypes.DWORD, ctypes.c_void_p]
    if kernel.CreatePseudoConsole(120 | 200 << 16, in_read, out_write, 0, ctypes.byref(console)) != 0:
        raise OSError("no pseudo console")
    size = ctypes.c_size_t()
    kernel.InitializeProcThreadAttributeList.argtypes = [ctypes.c_void_p, wintypes.DWORD, wintypes.DWORD, ctypes.c_void_p]
    kernel.InitializeProcThreadAttributeList(None, 1, 0, ctypes.byref(size))
    attributes = ctypes.create_string_buffer(size.value)
    right(kernel.InitializeProcThreadAttributeList(attributes, 1, 0, ctypes.byref(size)))
    kernel.UpdateProcThreadAttribute.argtypes = [ctypes.c_void_p, wintypes.DWORD, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p, ctypes.c_void_p]
    right(kernel.UpdateProcThreadAttribute(attributes, 0, 0x20016, console, ctypes.sizeof(console), None, None))
    startup = Startup()
    startup.cb = ctypes.sizeof(startup)
    startup.flags = 0x100  # no standard handles of the caller's
    startup.attributes = ctypes.cast(attributes, ctypes.c_void_p)
    made = Made()
    kernel.CreateProcessW.argtypes = [wintypes.LPCWSTR, wintypes.LPWSTR] + [ctypes.c_void_p] * 2 + [wintypes.BOOL, wintypes.DWORD, ctypes.c_void_p, wintypes.LPCWSTR, ctypes.c_void_p, ctypes.c_void_p]
    line = ctypes.create_unicode_buffer(subprocess.list2cmdline(command))
    right(kernel.CreateProcessW(None, line, None, None, False, 0x80000, None, None, ctypes.byref(startup), ctypes.byref(made)))
    kernel.CloseHandle(in_read)
    kernel.CloseHandle(out_write)
    said = []

    def read():
        data, got = ctypes.create_string_buffer(65536), wintypes.DWORD()
        while kernel.ReadFile(out_read, data, len(data), ctypes.byref(got), None) and got.value:
            said.append(data.raw[:got.value])
    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    if keys:
        type_when(said, after, lambda: kernel.WriteFile(in_write, keys, len(keys), ctypes.byref(wintypes.DWORD()), None))
    kernel.WaitForSingleObject(made.process, 120000)
    status = wintypes.DWORD()
    kernel.GetExitCodeProcess(made.process, ctypes.byref(status))
    time.sleep(0.3)
    kernel.ClosePseudoConsole(console)
    reader.join(10)
    return status.value, b"".join(said)


def posix(command, keys, after):
    import pty
    pid, screen = pty.fork()
    if pid == 0:
        try:
            os.execvp(command[0], command)
        finally:
            os._exit(127)
    said = []
    if keys:
        threading.Thread(target=type_when, args=(said, after, lambda: os.write(screen, keys)), daemon=True).start()
    while True:
        try:
            data = os.read(screen, 65536)
        except OSError:
            break
        if not data:
            break
        said.append(data)
    status = os.waitpid(pid, 0)[1]
    return status >> 8 if status & 127 == 0 else 128 + (status & 127), b"".join(said)


def shown(said):
    """The lines a screen of 120 columns shows after *said*."""
    cells, row, column, style = {}, 0, 0, ()
    for met in re.finditer(r"\x1b\[([?\d;]*)([A-Za-z])|\x1b\][^\x07]*\x07|([\r\n\x08])|([^\x1b])", said):
        numbers, kind, control, letter = met.groups()
        if letter:
            if column == 120:
                row, column = row + 1, 0
            cells[row, column] = (style, letter)
            column += 1
        elif control:
            row, column = (row + 1, column) if control == "\n" else (row, 0 if control == "\r" else max(0, column - 1))
        elif kind and not numbers.startswith("?"):
            many = [int(one or 0) for one in numbers.split(";")]
            step = max(1, many[0])
            if kind == "m":
                for one in many:
                    # 22 ends both bold and dim, 24 underlining, 39 a colour.
                    gone = {0: range(200), 22: (1, 2), 24: (4,), 39: range(30, 98)}.get(one, range(30, 98) if 30 <= one < 98 else ())
                    style = tuple(sorted({old for old in style if old not in gone} | (set() if one in (0, 22, 24, 39) else {one})))
            elif kind == "H":
                row, column = step - 1, max(1, many[1] if len(many) > 1 else 1) - 1
            elif kind in "ABCDG":
                row += {"A": -step, "B": step}.get(kind, 0)
                column = step - 1 if kind == "G" else column + {"C": step, "D": -step}.get(kind, 0)
            elif kind in "XKJ":
                first = 0 if many[0] == 2 and kind != "X" else column
                last = column + step if kind == "X" else 120 if many[0] != 1 else column + 1
                for at in range(first, last):
                    cells.pop((row, at), None)
                if kind == "J":
                    for place in [one for one in cells if one[0] > row or many[0] == 2]:
                        cells.pop(place)
    lines = []
    for number in range(max((at for at, _ in cells), default=-1) + 1):
        text, before = "", ()
        width = max((at for line, at in cells if line == number), default=-1) + 1
        for at in range(width):
            style, letter = cells.get((number, at), ((), " "))
            # A blank has a style nobody sees, and a console leaves it out.
            if letter != " " and style != before:
                text += f"[{';'.join(map(str, style))}]"
                before = style
            text += letter
        lines.append(text.rstrip())
    return "\n".join(lines)


def main():
    command, keys, after = sys.argv[1:], b"", b""
    if command[0] == "--keys":
        keys, command = command[1].encode().decode("unicode_escape").encode("latin-1"), command[2:]
    if command[0] == "--after":
        after, command = command[1].encode(), command[2:]
    status, said = (windows if os.name == "nt" else posix)(command, keys, after)
    sys.stdout.reconfigure(encoding="utf-8")
    print(shown(said.decode("utf-8", "replace")))
    print("status", status)


if __name__ == "__main__":
    main()
