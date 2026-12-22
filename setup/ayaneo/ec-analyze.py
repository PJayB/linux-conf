#!/usr/bin/env python3
"""Find EC RAM bytes that track the charging flap. Usage: ec-analyze.py ec-capture/ec.csv

ec.csv comes from ec-capture.sh (EC RAM window 0xFE800400, 256 bytes, every 0.25 s).
For each byte that changes, prints how well it tracks ACAD online ("agree" = fraction of
samples where "differs from its usual AC=0 value" matches AC), mean value per AC state, and
the start of its value sequence, most AC-correlated first. Names are from the DSDT (EC0.ECF2).
"""
import csv
import sys

NAMES = {0x00: "XXX0", 0x01: "XXX1", 0x02: "XXX2", 0x07: "SHIP", 0x0C: "ECBY", 0x11: "KBCD",
         0x1F: "RECV", 0x20: "RCMD", 0x21: "RCST", 0x22: "TESR", 0x2D: "USBP", 0x2E: "PCIP",
         0x2F: "MSIP", **{0x30 + i: f"EC3{i}" for i in range(7)}, 0x4B: "FNS1", 0x4F: "FNS2",
         0x62: "TSR2", 0x63: "TSI/HYST", 0x64: "TSHT", 0x65: "TSLT", 0x66: "TSSR",
         0x67: "CHGR.lo", 0x68: "CHGR.hi", 0x6A: "TBAT", 0x72: "TSR1", 0x73: "TSR3", 0x74: "TS4H",
         0x75: "TS4L", 0x7F: "LSTE", 0x80: "ECWR(AC bit0)", 0x81: "XX10", 0x82: "XX11.lo",
         0x83: "XX11.hi", 0x84: "B1DC.lo", 0x85: "B1DC.hi", 0x86: "B1FV.lo", 0x87: "B1FV.hi",
         0x88: "B1FC.lo", 0x89: "B1FC.hi", 0x8A: "XX15.lo", 0x8B: "XX15.hi", 0x8C: "B1ST",
         0x8D: "B1CR.lo", 0x8E: "B1CR.hi", 0x8F: "B1RC.lo", 0x90: "B1RC.hi", 0x91: "B1VT.lo",
         0x92: "B1VT.hi", 0x93: "BPCN", 0xC0: "VER1(UCSI)", 0xC1: "VER2", 0xC4: "CCI0", 0xC5: "CCI1",
         0xC6: "CCI2", 0xC7: "CCI3", 0xC8: "CTL0", 0xC9: "CTL1", 0xCA: "CTL2", 0xCB: "CTL3",
         0xCD: "CTL5", 0xCE: "CTL6", 0xCF: "STAS", **{0xD0 + i: f"MGI{i:X}" for i in range(11)}}

rows = list(csv.DictReader(open(sys.argv[1])))
ac = [int(r["ac"]) for r in rows]
ec = [bytes.fromhex(r["ec_hex"]) for r in rows]
print(f"{len(rows)} samples, AC=1 in {sum(ac)}, AC transitions: "
      f"{sum(a != b for a, b in zip(ac, ac[1:]))}")
if not 0 < sum(ac) < len(ac):
    print("AC never changed: no flapping captured, so no correlation possible.")

results = []
for off in range(len(ec[0])):
    vals = [e[off] for e in ec]
    if len(set(vals)) == 1:
        continue
    on = [v for v, a in zip(vals, ac) if a]
    off_ = [v for v, a in zip(vals, ac) if not a]
    mode0 = max(set(off_), key=off_.count) if off_ else None
    agree = sum((v != mode0) == bool(a) for v, a in zip(vals, ac)) / len(vals) if off_ else 0
    changes = sum(a != b for a, b in zip(vals, vals[1:]))
    results.append((agree, off, changes, on, off_, vals))

results.sort(reverse=True)
print(f"{len(results)} registers changed.\n")
print("off   name           agree  chg  mean@AC1  mean@AC0  values (first 40)")
for agree, off, changes, on, off_, vals in results:
    m1 = f"{sum(on) / len(on):8.1f}" if on else "       -"
    m0 = f"{sum(off_) / len(off_):8.1f}" if off_ else "       -"
    seq = " ".join(f"{v:02x}" for v in vals[:40])
    print(f"0x{off:02x}  {NAMES.get(off, ''):13s}  {agree:5.2f}  {changes:3d}  {m1}  {m0}  {seq}")
print("\nAC sequence:", "".join(map(str, ac[:160])))
print("UCSI mailbox 0xC0-0xDA (first sample):", ec[0][0xC0:0xDB].hex(" ") if len(ec[0]) > 0xDA else "-")
