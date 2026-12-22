#!/usr/bin/env python3
"""Summarise an EC transaction trace from ec-capture.sh. Usage: ec-analyze.py ec-capture/ec-trace.log

Parses the kernel EC driver's dynamic-debug output (Command(RD_EC/WR_EC/QR_EC) blocks with
EC_DATA(W)/(R) bytes) and the "ECCAP AC=n" markers, then prints:
  - which EC registers the firmware's AML reads/writes, and the values seen
  - registers whose value differs between AC=1 and AC=0 periods (charger-state candidates)
  - a timeline of EC query events (_Qxx) and writes around each AC change
"""
import re
import sys
from collections import Counter, defaultdict

cmd_re = re.compile(r"Command\((\w+)\) (started|stopped)")
data_re = re.compile(r"EC_DATA\((R|W)\) = 0x([0-9a-fA-F]{2})")
mark_re = re.compile(r"ECCAP AC=(\d)(.*)")
ts_re = re.compile(r"^(\S+)")

events = []          # (time, kind, detail)
reads = defaultdict(list)   # addr -> [(time, value, ac)]
writes = []          # (time, addr, value, ac)
queries = []         # (time, q, ac)
ac = None
cur = None           # [cmd, [(dir, byte)]]

for line in open(sys.argv[1], errors="replace"):
    t = (ts_re.match(line) or [None, "?"])[1][11:23]
    if m := mark_re.search(line):
        ac = int(m[1]); events.append((t, "AC", f"AC={ac}{m[2]}")); continue
    if ac is None:
        continue
    if m := cmd_re.search(line):
        if m[2] == "started":
            cur = [m[1], []]
        elif cur:
            cmd, b = cur
            w = [v for d, v in b if d == "W"]; r = [v for d, v in b if d == "R"]
            if cmd == "RD_EC" and w and r:
                reads[w[0]].append((t, r[-1], ac))
            elif cmd == "WR_EC" and len(w) >= 2:
                writes.append((t, w[0], w[1], ac)); events.append((t, "WR", f"EC[0x{w[0]:02x}] <- 0x{w[1]:02x}"))
            elif cmd == "QR_EC" and r:
                queries.append((t, r[-1], ac)); events.append((t, "Q", f"_Q{r[-1]:02X}"))
            cur = None
        continue
    if cur and (m := data_re.search(line)):
        cur[1].append((m[1], int(m[2], 16)))

acs = [e for e in events if e[1] == "AC"]
print(f"AC changes: {len(acs)}  reads: {sum(map(len, reads.values()))} of {len(reads)} registers  "
      f"writes: {len(writes)}  queries: {len(queries)}")
if not reads and not queries:
    print("No EC transactions parsed. Check the raw log format (grep 'ACPI: EC' ec-trace.log | head).")

print("\n== Query events (_Qxx) by AC state at the time ==")
for q, n in Counter((q, a) for _, q, a in queries).most_common():
    print(f"  _Q{q[0]:02X} AC={q[1]}: {n}")

print("\n== Registers read (addr: count, values; * = value distribution differs with AC) ==")
for addr in sorted(reads):
    s = reads[addr]
    on = Counter(v for _, v, a in s if a == 1); off = Counter(v for _, v, a in s if a == 0)
    flag = "*" if on and off and set(on) != set(off) else " "
    fmt = lambda c: " ".join(f"{v:02x}x{n}" for v, n in sorted(c.items()))
    print(f" {flag}0x{addr:02x}: {len(s):4d}  AC1[{fmt(on)}]  AC0[{fmt(off)}]")

print("\n== Writes ==")
for addr, n in Counter((a, v) for _, a, v, _ in writes).most_common(40):
    print(f"  EC[0x{addr[0]:02x}] <- 0x{addr[1]:02x}: {n}")

print("\n== Timeline (AC changes, queries, writes) ==")
for t, kind, d in events[:400]:
    print(f"  {t}  {d}")
