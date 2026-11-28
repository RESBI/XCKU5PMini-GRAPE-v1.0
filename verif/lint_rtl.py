#!/usr/bin/env python3
"""
verif/lint_rtl.py

Pillar 4 (rtl-c-python-behavioral-sim):
  Static Verilog structural linter for rtl/*.v and sim/tb_grape_top.v.
  Checks:
  1. All instantiated module names exist (excluding BD wrapper grape_bd_wrapper)
  2. Every named port connection (.port(sig)) matches the target module's exact port list
  3. No missing required input ports on instantiations
  4. Scalar CDC sync register names referenced by constrs/grape.xdc exist in RTL
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def strip_comments(txt: str) -> str:
    txt = re.sub(r"/\*.*?\*/", "", txt, flags=re.S)
    txt = re.sub(r"//.*", "", txt)
    return txt


def parse_module_ports(vfiles):
    mods = {}
    for vf in vfiles:
        txt = strip_comments(open(vf).read())
        for m in re.finditer(r"\bmodule\s+(\w+)\s*(?:#\s*\(.*?\))?\s*\((.*?)\)\s*;", txt, flags=re.S):
            mname = m.group(1)
            plist = m.group(2)
            ports = set(re.findall(r"\b(?:input|output|inout)\b[^,;]*?\b(\w+)\s*(?=[,)]|$)", plist))
            mods[mname] = {"file": os.path.basename(vf), "ports": ports}
    return mods


def check_instantiations(vfiles, mods):
    errors = []
    inst_count = 0
    # Match: mod_name [#(...)] inst_name ( .p1(s1), ... );
    pat = re.compile(r"\b(\w+)\s+(?:#\s*\([^;]*?\)\s*)?(\w+)\s*\(\s*(\.\w+\s*\([^;]*?)\)\s*;", re.S)
    ignore = {"module", "function", "task", "if", "else", "for", "while", "case", "always", "assign", "grape_bd_wrapper"}
    for vf in vfiles:
        txt = strip_comments(open(vf).read())
        for m in pat.finditer(txt):
            mtype, iname, body = m.group(1), m.group(2), m.group(3)
            if mtype in ignore:
                continue
            inst_count += 1
            if mtype not in mods:
                errors.append(f"{os.path.basename(vf)}: unknown module '{mtype}' in instance '{iname}'")
                continue
            conns = set(re.findall(r"\.(\w+)\s*\(", body))
            target_ports = mods[mtype]["ports"]
            extra = conns - target_ports
            missing = target_ports - conns
            if extra:
                errors.append(f"{os.path.basename(vf)}:{iname}({mtype}): unknown port(s) {sorted(extra)}")
            if missing:
                errors.append(f"{os.path.basename(vf)}:{iname}({mtype}): unconnected port(s) {sorted(missing)}")
    return inst_count, errors


def check_xdc_cdc_names():
    errors = []
    xdc = open(os.path.join(ROOT, "constrs", "grape.xdc")).read()
    top = open(os.path.join(ROOT, "rtl", "grape_top.v")).read()
    rst = open(os.path.join(ROOT, "rtl", "grape_rst_sync.v")).read()
    for sym in ["calib_s0", "lnk_s0", "r_irq_req", "irq_ack_s0"]:
        if sym not in top:
            errors.append(f"XDC CDC target '{sym}' missing in rtl/grape_top.v")
    for sym in ["ext_s0", "lock_s0"]:
        if sym not in rst:
            errors.append(f"XDC CDC target '{sym}' missing in rtl/grape_rst_sync.v")
    if "foreach" in xdc:
        errors.append("constrs/grape.xdc contains forbidden 'foreach' (Vivado XDC Pitfall #7)")
    return errors


def main():
    rtl_files = sorted(glob.glob(os.path.join(ROOT, "rtl", "*.v")))
    sim_files = sorted(glob.glob(os.path.join(ROOT, "sim", "*.v")))
    all_files = rtl_files + sim_files

    mods = parse_module_ports(all_files)
    inst_cnt, inst_errs = check_instantiations(all_files, mods)
    xdc_errs = check_xdc_cdc_names()
    all_errs = inst_errs + xdc_errs

    print("[PILLAR 4: PYTHON 3 STATIC VERILOG & XDC STRUCTURAL LINTER]")
    print(f"  Parsed modules           : {len(mods)} ({', '.join(sorted(mods.keys()))})")
    print(f"  Verified instantiations  : {inst_cnt}")
    print(f"  Port/hierarchy/XDC errors: {len(all_errs)}")
    for e in all_errs:
        print(f"    ERROR: {e}")
    print(f"  RESULT: {'PASS' if not all_errs else 'FAIL'}")
    return 0 if not all_errs else 1


if __name__ == "__main__":
    sys.exit(main())
