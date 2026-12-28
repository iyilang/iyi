"""What a gate asks of a process it started, on Linux, Windows and macOS: its children, how much memory it holds, and that
one stands still."""
import ctypes
import os
import signal
import subprocess
import sys

if sys.platform == "win32":
    from ctypes import wintypes

    class Entry(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("usage", wintypes.DWORD), ("pid", wintypes.DWORD), ("heap", ctypes.c_size_t),
                    ("module", wintypes.DWORD), ("threads", wintypes.DWORD), ("parent", wintypes.DWORD), ("priority", wintypes.LONG),
                    ("flags", wintypes.DWORD), ("name", wintypes.WCHAR * 260)]

    class Memory(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("faults", wintypes.DWORD)] + [(name, ctypes.c_size_t) for name in (
            "peak", "resident", "peak_paged", "paged", "peak_nonpaged", "nonpaged", "pagefile", "peak_pagefile")]

    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    for name in ("CreateToolhelp32Snapshot", "OpenProcess"):
        getattr(kernel, name).restype = wintypes.HANDLE
    kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel.Process32FirstW.argtypes = kernel.Process32NextW.argtypes = [wintypes.HANDLE, ctypes.POINTER(Entry)]
    kernel.K32GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.POINTER(Memory), wintypes.DWORD]
    suspend = ctypes.WinDLL("ntdll").NtSuspendProcess
    suspend.argtypes = [wintypes.HANDLE]

    def children(pid):
        snapshot = kernel.CreateToolhelp32Snapshot(2, 0)
        entry, found = Entry(size=ctypes.sizeof(Entry)), []
        more = kernel.Process32FirstW(snapshot, ctypes.byref(entry))
        while more:
            # A console's host is the system's.
            if entry.parent == pid and entry.name.lower() != "conhost.exe":
                found.append(entry.pid)
            more = kernel.Process32NextW(snapshot, ctypes.byref(entry))
        kernel.CloseHandle(snapshot)
        return found

    def resident(pid):
        process, held = kernel.OpenProcess(0x1000, False, pid), Memory(size=ctypes.sizeof(Memory))
        kernel.K32GetProcessMemoryInfo(process, ctypes.byref(held), held.size)
        kernel.CloseHandle(process)
        return held.resident

    def stop(pid):
        process = kernel.OpenProcess(0x0800, False, pid)
        if process:
            suspend(process)
            kernel.CloseHandle(process)
else:
    def ps(*asked):
        return subprocess.run(["ps", *asked], stdout=subprocess.PIPE, text=True).stdout

    def children(pid):
        """The processes *pid* started. One that has not begun its own program yet has its parent's command."""
        rows = [row.split(None, 2) for row in ps("-axo", "pid=,ppid=,command=").splitlines()]
        parents = {int(row[0]): row[2] for row in rows if len(row) == 3}
        return [int(row[0]) for row in rows if len(row) == 3 and int(row[1]) == pid and row[2] != parents.get(pid)]

    if sys.platform == "darwin":
        library = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)

        def resident(pid):
            """What the kernel charges the process for (`footprint`): its resident set also falls when the machine runs short and
            pages are compressed, though the process gave nothing back."""
            usage = (ctypes.c_uint64 * 64)()  # rusage_info_v2: a uuid, six numbers, the resident size, the footprint
            if library.proc_pid_rusage(pid, 2, ctypes.byref(usage)):
                raise OSError(ctypes.get_errno(), "proc_pid_rusage")
            return usage[9]
    else:
        def resident(pid):
            return int(ps("-o", "rss=", "-p", str(pid)) or 0) * 1024

    def stop(pid):
        try:
            os.kill(pid, signal.SIGSTOP)
        except ProcessLookupError:
            pass
