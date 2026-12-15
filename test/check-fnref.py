#!/usr/bin/env python3
# Copyright (c) 2026 Elide Technologies, Inc.
# SPDX-License-Identifier: MIT
"""check-fnref.py OBJDUMP NM READELF BINARY

Fails if BINARY's code materializes, or a relative relocation holds, the address one byte before a
function symbol (e.g. `lea sqlite3RowSetClear-1(%rip)`): post-link optimizers such as BOLT cannot
attribute such a reference to a function. x86-64 (RIP-relative lea) and AArch64 (adr, adrp+add) ELF;
the objects checked here are PIC, so absolute immediates are not addresses.
"""

import re
import subprocess
import sys


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout


def main():
    objdump, nm, readelf, binary = sys.argv[1:5]
    starts = {}
    symbols = set()
    for line in run(nm, "--defined-only", "--no-sort", binary).splitlines():
        parts = line.split()
        if len(parts) != 3:
            continue
        addr = int(parts[0], 16)
        symbols.add(addr)
        if parts[1] in "TtWw":
            starts.setdefault(addr, parts[2])
    if not starts:
        sys.exit(f"{binary}: no function symbols (stripped?)")

    targets = {}  # referenced address -> first referencing instruction
    pages = {}  # aarch64: register -> adrp page
    insn = re.compile(r"^\s*([0-9a-f]+):\s+(\S+)\s*(.*)$")
    disassembly = subprocess.Popen([objdump, "-d", "--no-show-raw-insn", binary], stdout=subprocess.PIPE, text=True)
    for line in disassembly.stdout:
        m = insn.match(line)
        if not m:
            continue
        pc, op, rest = m.groups()
        # Address materialization: x86-64 RIP-relative lea, AArch64 adr and adrp+add. Other operands
        # are memory accesses, and objdump also decodes data embedded in text as instructions.
        hit = re.search(r"#\s*0x([0-9a-f]+)", rest) if op.startswith("lea") and "%rip" in rest else None
        if op == "adrp":
            am = re.match(r"(\w+),\s*0x([0-9a-f]+)", rest)
            if am:
                pages[am.group(1)] = int(am.group(2), 16)
            continue
        if op == "adr":
            hit = re.search(r",\s*0x([0-9a-f]+)", rest)
        elif op == "add" and rest.count("#") == 1:
            am = re.match(r"(\w+),\s*(\w+),\s*#0x([0-9a-f]+)$", rest.split("//")[0].strip())
            if am and am.group(2) in pages:
                targets.setdefault(pages[am.group(2)] + int(am.group(3), 16), f"{pc}: {op} {rest}")
        if hit:
            targets.setdefault(int(hit.group(1), 16), f"{pc}: {op} {rest}")

    if disassembly.wait() != 0:
        sys.exit(f"{objdump} failed on {binary}")

    for line in run(readelf, "-r", "--wide", binary).splitlines():
        if "RELATIVE" in line:
            addend = line.split()[-1]
            try:
                targets.setdefault(int(addend, 16), f"relocation {line.split()[0]}")
            except ValueError:
                pass

    bad = [(a, w) for a, w in targets.items() if a + 1 in starts and a not in symbols]
    for addr, where in sorted(bad):
        print(f"{binary}: reference to {starts[addr + 1]}-1 (0x{addr:x}) at {where}")
    print(f"check-fnref: {len(targets)} references, {len(starts)} functions, {len(bad)} at function-1")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
