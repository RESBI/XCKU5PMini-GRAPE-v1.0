#!/usr/bin/env python3
"""
scripts/analyze_collapse.py

Publication-grade Matplotlib analysis, binary snapshot CRC32 reader, and
pilot-production bundle packager for XCKU5P Mini GRAPE (GrapeSim.exe) outputs.

Usage:
    python scripts/analyze_collapse.py out/collapse_8k_long
"""
import glob
import json
import os
import struct
import sys
import zipfile
import zlib
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.colors import Normalize
from matplotlib.cm import ScalarMappable

HEADER_SIZE = 160
FIELD_ACC = 1
FIELD_POT = 2


def read_grape_snapshot(path):
    """Read & CRC32-verify a GrapeSim 160-byte-header SoA binary snapshot."""
    with open(path, "rb") as f:
        h = f.read(HEADER_SIZE)
        if len(h) != HEADER_SIZE:
            raise ValueError(f"Short header in {path}")
        magic = h[0:8].decode("ascii", errors="replace")
        ver, endian, flags, cfg_crc = struct.unpack_from("<IIII", h, 8)
        if endian != 0x01020304:
            raise ValueError(f"Endian mismatch in {path}: 0x{endian:08X}")
        step, time, dt, n, wall_ms, pbytes = struct.unpack_from("<QddQQQ", h, 24)
        e_tot, lx, ly, lz = struct.unpack_from("<dddd", h, 72)
        pipes_vmp, freq_mhz, stored_pcrc, stored_hcrc = struct.unpack_from("<IIII", h, 136)
        total_fpga_cyc = struct.unpack_from("<Q", h, 152)[0]

        calc_hcrc = zlib.crc32(h[:148]) & 0xFFFFFFFF
        if calc_hcrc != stored_hcrc:
            raise ValueError(f"Header CRC32 mismatch in {path}: {calc_hcrc:#x} != {stored_hcrc:#x}")

        payload = f.read(pbytes)
        if len(payload) != pbytes:
            raise ValueError(f"Short payload in {path}")
        calc_pcrc = zlib.crc32(payload) & 0xFFFFFFFF
        if calc_pcrc != stored_pcrc:
            raise ValueError(f"Payload CRC32 mismatch in {path}: {calc_pcrc:#x} != {stored_pcrc:#x}")

    off = 0
    def take_f64():
        nonlocal off
        arr = np.frombuffer(payload, dtype="<f8", count=n, offset=off).copy()
        off += 8 * n
        return arr

    x, y, z = take_f64(), take_f64(), take_f64()
    vx, vy, vz = take_f64(), take_f64(), take_f64()
    ax = ay = az = phi = None
    if flags & FIELD_ACC:
        ax, ay, az = take_f64(), take_f64(), take_f64()
    if flags & FIELD_POT:
        phi = take_f64()
    mass = take_f64()
    pid = np.frombuffer(payload, dtype="<u8", count=n, offset=off).copy()
    off += 8 * n
    ptype = np.frombuffer(payload, dtype="<u1", count=n, offset=off).copy()

    return {
        "magic": magic, "version": ver, "flags": flags, "step": step,
        "time": time, "dt": dt, "N": n, "e_total": e_tot,
        "pipes": pipes_vmp >> 16, "vmp": pipes_vmp & 0xFFFF,
        "freq_mhz": freq_mhz, "total_fpga_cycles": total_fpga_cyc,
        "x": x, "y": y, "z": z, "vx": vx, "vy": vy, "vz": vz,
        "ax": ax, "ay": ay, "az": az, "phi": phi,
        "mass": mass, "id": pid, "type": ptype,
    }


def load_diag_csv(path):
    with open(path, "r", encoding="utf-8-sig") as f:
        header = [c.strip() for c in f.readline().strip().split(",")]
    data = np.loadtxt(path, delimiter=",", skiprows=1)
    if data.ndim == 1:
        data = data[None, :]
    return {col: data[:, idx] for idx, col in enumerate(header)}


def setup_style():
    plt.rcParams.update({
        "figure.dpi": 150,
        "savefig.dpi": 300,
        "font.size": 10,
        "axes.titlesize": 11.5,
        "axes.titleweight": "bold",
        "axes.labelsize": 10,
        "axes.grid": True,
        "grid.alpha": 0.28,
        "grid.linestyle": "--",
        "legend.framealpha": 0.9,
        "lines.linewidth": 1.6,
    })


def plot_fig1_collapse(d, out_dir):
    t = d["t"]
    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(8.5, 6.8), sharex=True,
                                   gridspec_kw={"height_ratios": [1.5, 1.0]})
    radii = [
        ("r01", "1% Mass", "#8B0000"),
        ("r05", "5% Mass", "#D62728"),
        ("r10", "10% Mass", "#FF7F0E"),
        ("r30", "30% Mass", "#2CA02C"),
        ("r50", "50% (Half-mass)", "#1F77B4"),
        ("r70", "70% Mass", "#9467BD"),
        ("r90", "90% (Halo)", "#7F7F7F"),
    ]
    for col, lbl, clr in radii:
        if col in d:
            ax1.semilogy(t, np.maximum(d[col], 1e-4), label=lbl, color=clr)
    ax1.semilogy(t, np.maximum(d["r_core"], 1e-4), label="Core radius $r_c$",
                 color="black", linestyle="--", linewidth=1.8)
    ax1.set_ylabel("Lagrangian & Core Radius (Henon units)")
    ax1.set_title("Core Collapse & Halo Expansion on XCKU5P Mini GRAPE")
    ax1.legend(ncol=4, fontsize=8.5, loc="upper left")

    ax2.semilogy(t, np.maximum(d["rho_core"], 1e-3), color="#C0392B", label=r"Central density $\rho_{\mathrm{core}}$")
    ax2.set_xlabel("Time $t$ (Henon $N$-body units)")
    ax2.set_ylabel(r"$\rho_{\mathrm{core}}$ ($M / R_v^3$)")
    ax2.legend(loc="upper left")
    fig.tight_layout()
    p = os.path.join(out_dir, "fig1_lagrangian_core_collapse.png")
    fig.savefig(p)
    plt.close(fig)
    return p


def plot_fig2_segregation(d, out_dir):
    t = d["t"]
    fig, (ax1, ax2, ax3) = plt.subplots(3, 1, figsize=(8.5, 8.2), sharex=True)

    ax1.semilogy(t, np.maximum(d["r50_light"], 1e-4), color="#1F77B4", label="Light stars $r_{50,L}$")
    ax1.semilogy(t, np.maximum(d["r50_heavy"], 1e-4), color="#D62728", label="Heavy stars $r_{50,H}$")
    ax1.semilogy(t, np.maximum(d["r10_light"], 1e-4), color="#6BAED6", linestyle="--", label="Light $r_{10,L}$")
    ax1.semilogy(t, np.maximum(d["r10_heavy"], 1e-4), color="#FB6A4A", linestyle="--", label="Heavy $r_{10,H}$")
    ax1.set_ylabel("Species Radii")
    ax1.set_title("Two-Component Mass Segregation & Spitzer Equipartition Instability")
    ax1.legend(ncol=2, fontsize=8.5)

    ax2.plot(t, 100.0 * d["f_heavy_core"], color="#B22222", linewidth=1.9,
             label="Heavy-star mass fraction inside $r_{10}$ (%)")
    ax2.axhline(100.0 * d["f_heavy_core"][0], color="gray", linestyle=":", label=f"Initial ({100*d['f_heavy_core'][0]:.1f}%)")
    ax2.set_ylabel("Core Heavy Mass (%)")
    ax2.legend(loc="lower right", fontsize=8.5)

    ratio_T = d["T_heavy"] / np.maximum(d["T_light"], 1e-12)
    ax3.plot(t, ratio_T, color="#2E86AB", label=r"Kinetic energy ratio $\langle K_H \rangle / \langle K_L \rangle$")
    ax3.axhline(1.0, color="#2CA02C", linestyle="--", label="Equipartition ($=1.0$)")
    ax3.set_xlabel("Time $t$ (Henon $N$-body units)")
    ax3.set_ylabel(r"$\langle K_H \rangle / \langle K_L \rangle$")
    ax3.legend(loc="upper right", fontsize=8.5)

    fig.tight_layout()
    p = os.path.join(out_dir, "fig2_mass_segregation.png")
    fig.savefig(p)
    plt.close(fig)
    return p


def plot_fig3_negative_heat_capacity(d, out_dir):
    t = d["t"]
    # Skip initial violent-relaxation transient (first 15% of time) when fitting secular Cv
    mask = t >= (0.15 * t[-1])
    if np.sum(mask) < 5:
        mask = np.ones_like(t, dtype=bool)
    Tc = d["T_core"]
    Th = d["T_halo"]
    Ec = d["E_core"]

    # Linear fit E_core = Cv * T_core + b -> Cv = dE_core / dT_core (< 0 proves negative heat capacity!)
    slope_cv, intercept = np.polyfit(Tc[mask], Ec[mask], 1)
    corr = float(np.corrcoef(Tc[mask], Ec[mask])[0, 1]) if np.std(Tc[mask]) > 0 else 0.0

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(10.5, 4.4))

    ax1.plot(t, Tc, color="#D62728", label=r"Core temperature $T_{\mathrm{core}} = \sigma_c^2$")
    ax1.plot(t, Th, color="#1F77B4", label=r"Halo temperature $T_{\mathrm{halo}} = \sigma_h^2$")
    ax1.set_xlabel("Time $t$ (Henon units)")
    ax1.set_ylabel("Specific Kinetic Temperature $T$")
    ax1.set_title("Gravothermal Core Heating vs Halo Cooling")
    ax1.legend(fontsize=8.5)

    sc = ax2.scatter(Tc[mask], Ec[mask], c=t[mask], cmap="viridis", s=16, alpha=0.85, edgecolors="none")
    x_fit = np.linspace(np.min(Tc[mask]), np.max(Tc[mask]), 100)
    ax2.plot(x_fit, slope_cv * x_fit + intercept, "r--", linewidth=1.8,
             label=f"Fit $C_V = dE_c/dT_c = {slope_cv:.3f}$ ($r={corr:.3f}$)")
    ax2.set_xlabel(r"Core Temperature $T_{\mathrm{core}}$")
    ax2.set_ylabel(r"Core Total Energy $E_{\mathrm{core}}$")
    ax2.set_title("Negative Heat Capacity Caloric Curve ($C_V < 0$)")
    ax2.legend(fontsize=8.5, loc="upper right")
    cb = fig.colorbar(sc, ax=ax2)
    cb.set_label("Time $t$")

    fig.tight_layout()
    p = os.path.join(out_dir, "fig3_negative_heat_capacity.png")
    fig.savefig(p)
    plt.close(fig)
    return p, float(slope_cv), corr


def plot_fig4_snapshots(out_dir):
    snaps = sorted(glob.glob(os.path.join(out_dir, "*_snap_*.bin")))
    if len(snaps) < 2:
        return None
    pick_idx = [0, len(snaps) // 2, len(snaps) - 1]
    picked = [read_grape_snapshot(snaps[i]) for i in pick_idx]

    fig, axes = plt.subplots(1, 3, figsize=(11.2, 3.8), sharex=True, sharey=True)
    lim = 2.5
    for ax, sn in zip(axes, picked):
        light = (sn["type"] == 0)
        heavy = (sn["type"] == 1)
        # Center on potential-weighted core if phi present
        if sn["phi"] is not None:
            w = sn["mass"] * np.maximum(0.0, -sn["phi"]) ** 4
            wsum = float(np.sum(w))
            if wsum > 0.0:
                cx = float(np.sum(w * sn["x"]) / wsum)
                cy = float(np.sum(w * sn["y"]) / wsum)
            else:
                cx = float(np.average(sn["x"], weights=sn["mass"]))
                cy = float(np.average(sn["y"], weights=sn["mass"]))
        else:
            cx = float(np.average(sn["x"], weights=sn["mass"]))
            cy = float(np.average(sn["y"], weights=sn["mass"]))

        l_idx = np.flatnonzero(light)
        h_idx = np.flatnonzero(heavy)
        if len(l_idx) > 12000:
            l_idx = l_idx[::max(1, len(l_idx) // 12000)]
        if len(h_idx) > 6000:
            h_idx = h_idx[::max(1, len(h_idx) // 6000)]
        ax.scatter(sn["x"][l_idx] - cx, sn["y"][l_idx] - cy, s=1.6, c="#4A90D9", alpha=0.30, label="Light", rasterized=True)
        ax.scatter(sn["x"][h_idx] - cx, sn["y"][h_idx] - cy, s=6.5, c="#E63946", alpha=0.82, label="Heavy (5x)", rasterized=True)
        ax.set_xlim(-lim, lim)
        ax.set_ylim(-lim, lim)
        ax.set_aspect("equal")
        ax.set_title(f"$t = {sn['time']:.1f}$ (step {sn['step']})")
        ax.set_xlabel("$x - x_c$")
    axes[0].set_ylabel("$y - y_c$")
    axes[0].legend(loc="upper right", fontsize=8, markerscale=1.8)
    fig.suptitle("Spatial Mass Segregation from Binary CRC32 Snapshots", fontweight="bold")
    fig.tight_layout()
    p = os.path.join(out_dir, "fig4_snapshot_evolution.png")
    fig.savefig(p)
    plt.close(fig)
    return p


def plot_fig5_hardware(d, out_dir):
    t = d["t"]
    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(8.5, 5.8), sharex=True)

    ax1.semilogy(t, np.maximum(d["e_drift_rel"], 1e-8), color="#1F77B4", label=r"Relative energy drift $|\Delta E / E_0|$")
    ax1_r = ax1.twinx()
    ax1_r.plot(t, d["Q_vir"], color="#FF7F0E", alpha=0.75, label="Virial ratio $Q = K/|W|$")
    ax1_r.axhline(0.5, color="gray", linestyle=":", linewidth=1.0)
    ax1.set_ylabel(r"$|\Delta E / E_0|$")
    ax1_r.set_ylabel("Virial Ratio $Q$")
    ax1.set_title("Numerical Stability & XCKU5P Mini FPGA Sustained Throughput")
    h1, l1 = ax1.get_legend_handles_labels()
    h2, l2 = ax1_r.get_legend_handles_labels()
    ax1.legend(h1 + h2, l1 + l2, loc="upper right", fontsize=8.5)

    gpps = d["fpga_gpps"] if "fpga_gpps" in d else (d["fpga_gflops"] / 38.0)
    ax2.plot(t, gpps, color="#2CA02C", label="Per-step sustained Gpps (Giga pairs/s)")
    ax2_r = ax2.twinx()
    ax2_r.plot(t, d["fpga_gflops"], color="#1B7837", alpha=0.0)
    ax2_r.set_ylim(ax2.get_ylim()[0] * 38.0, ax2.get_ylim()[1] * 38.0)
    ax2.set_xlabel("Time $t$ (Henon units)")
    ax2.set_ylabel("Sustained Gpps")
    ax2_r.set_ylabel("Sustained GFLOPS (38 ops)")
    ax2.legend(loc="lower right", fontsize=8.5)

    fig.tight_layout()
    p = os.path.join(out_dir, "fig5_hardware_telemetry.png")
    fig.savefig(p)
    plt.close(fig)
    return p


def main():
    if len(sys.argv) < 2:
        print("Usage: python scripts/analyze_collapse.py <out_dir>")
        sys.exit(1)
    out_dir = sys.argv[1]
    diag_files = glob.glob(os.path.join(out_dir, "*_diag.csv"))
    if not diag_files:
        raise FileNotFoundError(f"No *_diag.csv found in {out_dir}")
    diag_path = diag_files[0]
    d = load_diag_csv(diag_path)

    setup_style()
    figs = []
    figs.append(plot_fig1_collapse(d, out_dir))
    figs.append(plot_fig2_segregation(d, out_dir))
    p3, cv_fit, cv_corr = plot_fig3_negative_heat_capacity(d, out_dir)
    figs.append(p3)
    p4 = plot_fig4_snapshots(out_dir)
    if p4:
        figs.append(p4)
    figs.append(plot_fig5_hardware(d, out_dir))

    # Compute summary metrics JSON for pilot-production report
    metrics = {
        "diag_rows": int(len(d["t"])),
        "t_start": float(d["t"][0]),
        "t_end": float(d["t"][-1]),
        "r_core_init": float(d["r_core"][0]),
        "r_core_min": float(np.min(d["r_core"])),
        "r_core_final": float(d["r_core"][-1]),
        "rho_core_init": float(d["rho_core"][0]),
        "rho_core_peak": float(np.max(d["rho_core"])),
        "rho_enhancement": float(np.max(d["rho_core"]) / max(d["rho_core"][0], 1e-12)),
        "f_heavy_core_init": float(d["f_heavy_core"][0]),
        "f_heavy_core_peak": float(np.max(d["f_heavy_core"])),
        "f_heavy_core_final": float(d["f_heavy_core"][-1]),
        "segregation_r50_ratio_final": float(d["r50_light"][-1] / max(d["r50_heavy"][-1], 1e-12)),
        "T_core_init": float(d["T_core"][0]),
        "T_core_peak": float(np.max(d["T_core"])),
        "T_core_over_T_halo_peak": float(np.max(d["T_core"] / np.maximum(d["T_halo"], 1e-12))),
        "negative_heat_capacity_Cv": cv_fit,
        "negative_heat_capacity_corr_r": cv_corr,
        "max_energy_drift_rel": float(np.max(d["e_drift_rel"])),
        "final_energy_drift_rel": float(d["e_drift_rel"][-1]),
        "mean_fpga_gpps": round(float(np.mean(d["fpga_gpps"] if "fpga_gpps" in d else d["fpga_gflops"] / 38.0)), 2),
        "mean_fpga_gflops": round(float(np.mean(d["fpga_gflops"])), 2),
        "csum_all_ok": bool(np.all(d["csum_ok"] > 0.5)),
    }
    mpath = os.path.join(out_dir, "report_metrics.json")
    with open(mpath, "w", encoding="utf-8") as f:
        json.dump(metrics, f, indent=2)

    # Package lightweight pilot-production bundle for easy upload
    bundle_path = os.path.join(out_dir, "pilot_production_bundle.zip")
    with zipfile.ZipFile(bundle_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for pat in ["*_diag.csv", "*_meta.json", "report_metrics.json", "hw_bench.log", "fig*.png"]:
            for fp in sorted(glob.glob(os.path.join(out_dir, pat))):
                zf.write(fp, os.path.basename(fp))

    print("=== ANALYSIS COMPLETE ===")
    print(f"  Core radius r_c    : {metrics['r_core_init']:.4f} -> min {metrics['r_core_min']:.4f} (final {metrics['r_core_final']:.4f})")
    print(f"  Central density    : {metrics['rho_core_init']:.2f} -> peak {metrics['rho_core_peak']:.2f} ({metrics['rho_enhancement']:.1f}x)")
    print(f"  Core heavy mass %  : {100*metrics['f_heavy_core_init']:.1f}% -> peak {100*metrics['f_heavy_core_peak']:.1f}%")
    print(f"  Negative Heat Cap  : Cv = {metrics['negative_heat_capacity_Cv']:.4f} (r = {metrics['negative_heat_capacity_corr_r']:.3f})")
    print(f"  Mean FPGA Perf     : {metrics['mean_fpga_gpps']:.2f} Gpps ({metrics['mean_fpga_gflops']:.1f} GFLOPS) | max dE/E = {metrics['max_energy_drift_rel']:.3e}")
    print(f"  Pilot bundle ready : {bundle_path}")


if __name__ == "__main__":
    main()
