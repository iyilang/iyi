#!/usr/bin/env python3
"""One arm64 Linux program under kernels of 16 KiB and 64 KiB pages, in a machine emulated whole (bench/native_arm_linux_exercise.sh, 7).

  arm_pages.py fetch DIR             the two kernels, by the sums below, out of the distributions' packages (curl, dpkg-deb, tar)
  arm_pages.py run QEMU DIR PROGRAM  starts qemu-system-aarch64 on each with PROGRAM as the machine's one program: it runs
                                     when the kernel is up, with no /proc and no other file, and the machine ends with it

A user-mode emulator has the pages of the machine it runs on, and CI's arm64 machines have 4 KiB.

Exit status: 0 when the program says what it must on both, 1 when it says something else, 2 when nothing was compared.
"""
import hashlib
import os
import subprocess
import sys
import tempfile

# pages: (package, sha256 of it). The Raspberry Pi 5's kernel and Asahi's have the first, RHEL's and Ubuntu's `64k` the second.
KERNELS = {
    16384: ("https://snapshot.debian.org/archive/debian/20250901T000000Z/pool/main/l/linux-signed-arm64/"
            "linux-image-6.12.43+deb13-arm64-16k_6.12.43-1_arm64.deb",
            "28053095361704d844a9eadf001c6e6fa05415055bb0f5dc52c9dd51d069771f"),
    65536: ("https://launchpad.net/ubuntu/+archive/primary/+files/linux-image-unsigned-6.8.0-31-generic-64k_6.8.0-31.31_arm64.deb",
            "a706d1a8cfb2928c24563923f352bfb17fbef9f1ee2f0da7a5e916fa30cfedfd"),
}
SAYS = ["live objects lost: 0 0 0", "words not zero: 0 0", "a task: 500", "a thread: 5000"]


def kernel(directory, pages):
    return os.path.join(directory, f"kernel-{pages}")


def fetch(directory):
    os.makedirs(directory, exist_ok=True)
    for pages, (url, wanted) in KERNELS.items():
        package = kernel(directory, pages) + ".deb"
        subprocess.run(["curl", "-fsSL", "--retry", "5", "--retry-all-errors", "-o", package, url], check=True)
        with open(package, "rb") as file:
            found = hashlib.sha256(file.read()).hexdigest()
        if found != wanted:
            sys.exit(f"  {url}: sha256 {found}, not {wanted}")
        files = subprocess.Popen(["dpkg-deb", "--fsys-tarfile", package], stdout=subprocess.PIPE)
        with open(kernel(directory, pages), "wb") as out:
            subprocess.run(["tar", "-xOf", "-", "--wildcards", "./boot/vmlinuz*"], stdin=files.stdout, stdout=out, check=True)
        files.stdout.close()
        files.wait()  # tar has what it asked for: a broken pipe is no fault
        os.remove(package)
    return 0


def archive(program):
    """An initramfs (cpio, newc) of the one file /init."""
    data = b""
    with open(program, "rb") as file:
        body = file.read()
    for name, mode, content in (("init", 0o100755, body), ("TRAILER!!!", 0, b"")):
        fields = [0, mode, 0, 0, 1, 0, len(content), 0, 0, 0, 0, len(name) + 1, 0]
        head = b"070701" + b"".join(b"%08X" % field for field in fields) + name.encode() + b"\0"
        for part in (head, content):
            data += part + b"\0" * (-len(part) % 4)
    return data


def run(emulator, directory, program):
    status = 0
    with tempfile.NamedTemporaryFile(suffix=".cpio") as image:
        image.write(archive(program))
        image.flush()
        for pages in KERNELS:
            if not os.path.exists(kernel(directory, pages)):
                print(f"  no kernel of {pages}-byte pages in {directory}")
                return 2
            command = [emulator, "-M", "virt", "-cpu", "cortex-a76", "-accel", "tcg", "-smp", "2", "-m", "1024", "-nographic",
                       "-no-reboot", "-nic", "none", "-kernel", kernel(directory, pages), "-initrd", image.name,
                       "-append", "console=ttyAMA0 quiet panic=-1 rdinit=/init"]
            try:
                ran = subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600)
                said = ran.stdout.decode("utf-8", "replace").replace("\r", "")
            except subprocess.TimeoutExpired as late:
                said = (late.stdout or b"").decode("utf-8", "replace").replace("\r", "") + "\n(600 s)"
            lines = said.split("\n")
            # A kernel that did not come up, or gave the program no console, says nothing of the program.
            if not any("Kernel panic" in line and "init" in line for line in lines):
                print("\n".join("    " + line for line in lines[-20:]))
                print(f"  {pages}-byte pages: the machine did not get to the program's end")
                return 2
            wrong = [line for line in SAYS if line not in lines]
            if wrong:
                shown = [line for line in lines if line.strip() and not line.startswith("[")]
                print(f"  {pages}-byte pages: {' | '.join(shown[:6])}")
                status = 1
            else:
                print(f"  {pages}-byte pages: {' | '.join(SAYS)}")
    return status


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "fetch":
        sys.exit(fetch(sys.argv[2]))
    if len(sys.argv) == 5 and sys.argv[1] == "run":
        sys.exit(run(*sys.argv[2:]))
    print(__doc__)
    sys.exit(2)
