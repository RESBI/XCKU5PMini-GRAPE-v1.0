# XCKU5PMini-GRAPE-v1.0

**English** | [简体中文](README_CN.md)

![Jingnengguan XCKU5PMini FPGA Board](docs/images/IMG_20261121_165633.jpg)

A collisionless astrophysical $N$-body direct-summation gravity accelerator (v1.0) built for the **Jingnengguan (精能冠) XCKU5PMini** FPGA board (AMD/Xilinx Kintex UltraScale+ `xcku5p-ffvb676-1-e`, `-1` speed grade, PCIe Gen3 x4, 1 GB onboard DDR4).

The compute core uses multiplier-free **17-bit Logarithmic Number System (LNS)** pipelines arranged as **64 physical pipelines × 8-way Virtual Multiple Pipelines (512 VMP)**, closing timing at **300 MHz** in Vivado 2024.2 with zero violations (`WNS = +0.072 ns`). On real silicon, the board sustains **18.76 Gpps** (**713.0 GFLOPS** equivalent at 38 ops/pair, 97.7% peak efficiency) at $N=262{,}144$, achieves **0.1440%** RMS force error against IEEE-754 FP64 on a Plummer sphere (meeting the GRAPE-5 $\le 0.35\%$ criterion), and completed a continuous 3.94-hour, 60,000-step $N=65{,}536$ cold-collapse run with zero checksum errors.

> [!WARNING]
> **Power Consumption and Thermal Safety Notice**
>
> The default build profile (`MAX`: 64 pipes @ 300 MHz, 82.27% CLB LUT utilization) draws substantial dynamic power and generates significant heat under sustained full load. Always monitor the FPGA die temperature via Vivado Hardware Manager (SYSMON) during bring-up and long-duration simulations, and ensure adequate chassis airflow.
>
> For multi-hour continuous runs, upgrading the heatsink or adding dedicated active airflow is recommended where necessary and feasible. However, **please note that both prolonged overheating and improper heatsink replacement (e.g., uneven mounting pressure cracking the die, poor thermal interface contact, or shorting nearby components) can permanently damage the board.** If cooling headroom is limited, consider building the lower-power `BALANCED` (250 MHz) or `SAFE` (200 MHz) profile instead.

---

## 1. Background: The University of Tokyo GRAPE Project & Positioning

**GRAPE (GRAvity PipE)** is a lineage of special-purpose astrophysical $N$-body supercomputers initiated in 1989 at the University of Tokyo by Daiichiro Sugimoto, Junichiro Makino, Tomoyoshi Ito, and Toshikazu Ebisuzaki, later joined by Makoto Taiji, Toshiyuki Fukushige, and Atsushi Kawai ([Sugimoto et al. 1990](https://www.singulium.org/paper?doi=10.1038%2F345033a0); [Makino & Saitoh 2012, PTEP](https://academic.oup.com/ptep/article/2012/1/01A303/1568935)). Its core architectural principle is offloading the $O(N^2)$ pairwise Newtonian gravity calculation—which accounts for over 99% of compute time—onto hardwired digital pipelines while leaving $O(N)$ orbit integration and control on a general-purpose host.

The GRAPE family follows a classic **odd/even generation split**:
- **Odd generations** (GRAPE-1, 3, 5, 7, 9-G5): Target **collisionless systems** (galaxies, dark-matter halos, large-scale structure), using compact Logarithmic Number System (LNS) pipelines to maximize pipeline density and cost-efficiency.
- **Even generations** (GRAPE-2, 4, 6, 9-G6): Target **collisional systems** (globular-cluster cores, supermassive black hole binaries), using high-precision floating-point/wide fixed-point arithmetic with fourth-order Hermite (acceleration + jerk) pipelines.

**Where `XCKU5PMini-GRAPE-v1.0` sits in the GRAPE lineage**:
- **Architecture & Accuracy Counterpart — GRAPE-5**: This design directly follows the odd-generation collisionless architecture of [GRAPE-5 (Kawai et al. 2000, PASJ)](https://academic.oup.com/pasj/article-abstract/52/4/659/2949247): 32-bit two's-complement coordinates, 17-bit LNS internal arithmetic (`1s + 1nz + 7e + 8m`), 64-bit fixed-point accumulation, and Virtual Multiple Pipelines (VMP), without a Hermite jerk datapath. With unbiased `+0.5` midpoint LUTs, measured RMS force error is reduced to **0.1440%** (vs.\ ~**0.3%** on GRAPE-5).
- **FPGA Form-Factor & Throughput Counterpart — GRAPE-7**: In hardware implementation, it corresponds to the commercial-FPGA-based [GRAPE-7 (Kawai & Fukushige 2006)](https://www.semanticscholar.org/paper/%24158-GFLOPS-astrophysical-N-body-simulation-with-Kawai-Fukushige/fc22c47501458191f43a82ab9d27c37e9fa0860d) (which shipped with GRAPE-5-equivalent collisionless pipelines), delivering throughput between the 6-FPGA GRAPE-7 Model 600 and the 4-FPGA GRAPE-7 Model 800 on a single entry-level Kintex UltraScale+ chip.

---

## 2. Key Specifications & Comparison Against GRAPE-5 / GRAPE-7

### 2.1 Measured Specifications (`MAX` Profile)

| Parameter | v1.0 Measured (`MAX` Profile) | Notes |
| :--- | :--- | :--- |
| **Target Board** | Jingnengguan (精能冠) XCKU5PMini (`xcku5p-ffvb676-1-e`) | PCIe Gen3 x4 (XDMA) + 1 GB DDR4 |
| **Compute Array** | 64 physical pipes × 8-way VMP = 512 virtual pipes | 300 MHz core clock; **19.20 Gpps / 729.6 GFLOPS** theoretical peak |
| **Resource Utilization** | LUT 82.27% · FF 38.69% · BRAM 55.73% · URAM 50.00% · DSP 0.16% | Only 3 DSP48E2 slices used (multiplier-free LNS datapath) |
| **Timing Closure** | `WNS = +0.072 ns`, `WHS = +0.010 ns` | Vivado 2024.2; 0 violations across 550,633 endpoints |
| **Numerical Accuracy (Plummer $N=2{,}048, \epsilon=0.02$)** | Force RMS **0.1440%**, Potential RMS **0.0894%** | Verified against host IEEE-754 FP64; DMA XOR-16 checksum matched |
| **Sustained Throughput ($N^2$ pairs)** | 16K: 17.24 · 64K: 18.67 · 128K: 18.73 · 256K: **18.76 Gpps** | Automatic host J-chunking for $N > 65{,}536$; 18.51 Gpps wall at 256K |
| **Long-Duration Stability (64K, 60,000 steps)** | 3.94 hours steady **18.67 Gpps**, `csum_fail = 0` | Final energy drift $|\Delta E/E_0| = 4.49\times 10^{-5}$ |

### 2.2 Performance Comparison Against GRAPE-5 and GRAPE-7

To avoid discrepancies between historical `30 ops/pair` and modern `38 ops/pair` conventions, all systems are compared below on unified **directed pair rate (Gpps)** and **38 ops/pair equivalent GFLOPS**:

| System | Year & Hardware | Pipelines × Clock | Peak Pair Rate | Equiv. Peak (@38 ops) | Force RMS Error | Typical Board Power | Host Interface |
| :--- | :--- | :--- | ---: | ---: | ---: | ---: | :--- |
| **[GRAPE-5](https://arxiv.org/pdf/astro-ph/9909116)** (1 board) | 1999 · 8× G5 ASIC (0.5 µm) | 16 phys (96 VMP) @ 80 MHz | 1.28 Gpps | 48.6 GFLOPS* | ~0.3% | ~70 W | PCI (PHIB+Hlink) |
| **[GRAPE-7 M600](http://www.kfcr.jp/grape7-e.html)** | 2006 · 6× Cyclone II (EP2C70) | 120 phys @ 100 MHz | 12.00 Gpps | 456.0 GFLOPS | ~0.3% | 20–30 W | PCI-X / PCIe x4 |
| **[GRAPE-7 M800](http://www.kfcr.jp/grape7-e.html)** | 2006 · 4× Cyclone III (EP3C120) | 128 phys @ 170 MHz | 21.76 Gpps | 827.0 GFLOPS | ~0.3% | ~30 W | PCIe x16 |
| **XCKU5PMini-GRAPE-v1.0** | **2026 · 1× XCKU5P (16 nm FPGA)** | **64 phys (512 VMP) @ 300 MHz** | **19.20 Gpps** (**18.76** meas.) | **729.6 GFLOPS** (**713.0** meas.) | **0.1440%** | **~15–20 W** | **PCIe Gen3 x4** |

*\*Note: GRAPE-5 originally reported `38.4 GFLOPS` using `30 ops/pair`, which corresponds to `48.6 GFLOPS` at `38 ops/pair`.*

On a single compact FPGA board, `XCKU5PMini-GRAPE-v1.0` delivers roughly **15×** the peak pair rate of a full 8-chip **GRAPE-5** board with ~**2×** lower RMS force error at ~1/4 the power, outperforms the 6-FPGA **GRAPE-7 Model 600** by **1.6×**, and reaches ~**88%** of the 4-FPGA **GRAPE-7 Model 800** peak throughput.

---

## 3. Architecture Overview

The SoC spans three clock domains: the PCIe XDMA host interface (125 MHz), the DDR4 MIG memory subsystem (100 MHz reference oscillator), and the gravity compute engine (300 MHz MMCM). The host configures BAR0 CSRs and transfers particle arrays via XDMA to onboard DDR4. During execution, the engine streams up to 65,536 source particles ($j$-particles) into an on-chip 1 MB UltraRAM cache (`JBUF`) and broadcasts them through a two-level explicit register tree to 8 clusters (64 physical 19-stage `II=1` 17-bit LNS pipelines).

```mermaid
flowchart LR
    Host["Host Software<br/>GrapeHost / GrapeSim"]
    subgraph FPGA["Jingnengguan XCKU5PMini (xcku5p-ffvb676-1-e)"]
        XDMA["XDMA PCIe Gen3 x4<br/>125 MHz<br/>BAR0 CSR + H2C/C2H"]
        SC["AXI SmartConnect"]
        DDR["MIG DDR4 1 GB<br/>(Particle & Result Buffers)"]
        subgraph CORE["grape_top (300 MHz Compute Domain)"]
            DMA["128-bit AXI4 DMA<br/>+ Real-Time XOR-16"]
            JBUF["1 MB URAM JBUF<br/>32×URAM288 (65,536 particles)"]
            ARR["64 × 17-bit LNS Pipelines<br/>8-Way VMP (512 virtual pipes)<br/>19-stage II=1 · Zero RAW Hazard"]
        end
    end

    Host <-->|PCIe Gen3 x4| XDMA
    XDMA <--> SC
    SC <--> DDR
    XDMA -->|AXI4-Lite CSR| CORE
    SC <-->|128-bit AXI4| DMA
    DMA --> JBUF --> ARR --> DMA
```

*For the full 17-bit LNS mathematical derivation, 19-stage pipeline microarchitecture, 8-way VMP zero-RAW-hazard proof, and 300 MHz timing-closure details, see the [Architecture Guide](docs/ARCHITECTURE.md). For the BAR0 CSR map, DDR4 layout, binary particle packing, and snapshot formats, see the [Host–FPGA Communication Protocol](docs/PROTOCOL.md).*

---

## 4. End-to-End Build, Bring-Up & Usage Guide

### 4.1 Prerequisites

- **FPGA Toolchain**: AMD/Xilinx **Vivado 2024.2** ($\ge 16\text{ GB}$ host RAM recommended; build scripts default to `-jobs 2` to keep peak memory bounded).
- **Host OS & Driver**: Windows 10/11 x64 with the Xilinx XDMA Windows driver installed (verified with `XDMA.sys 2017.4` and later).
- **Host Compiler**: No Visual Studio installation required; the build scripts invoke the built-in Windows .NET Framework 4.x C# compiler (`%WINDIR%\Microsoft.NET\Framework64\v4.0.30319\csc.exe`).
- **Analysis & Offline Verification (Optional)**: Python 3.9+ (`numpy`, `matplotlib`) and `g++` (for C++ LNS unit verification under `verif/`).

---

### 4.2 Creating the Vivado Project & Building the Bitstream

`scripts/build.tcl` creates the Vivado project, imports RTL and constraints, generates the Block Design (`bd/grape_bd.tcl`), and runs synthesis, implementation, and bitstream generation. Four build profiles are available via `-tclargs`:

| Profile (`-tclargs`) | Pipes × VMP | Core Clock | Theoretical Peak (38 ops/pair) | Recommended Use |
| :--- | :--- | :--- | :--- | :--- |
| **`MAX` (Default)** | **64 × 8 = 512** | **300 MHz** | **19.20 Gpps / 729.6 GFLOPS** | Default silicon-verified build (82.27% LUT; monitor thermals) |
| **`BALANCED`** | 48 × 8 = 384 | 250 MHz | 12.00 Gpps / 456.0 GFLOPS | First-level fallback with lower power and wider timing margin |
| **`SAFE`** | 32 × 8 = 256 | 200 MHz | 6.40 Gpps / 243.2 GFLOPS | Low-power bring-up profile for passive/limited airflow |
| **`EXTREME`** | 80 × 8 = 640 | 300 MHz | 24.00 Gpps / 912.0 GFLOPS | Experimental high-LUT profile (timing closure not guaranteed) |

From the repository root in PowerShell (adjust the `vivado.bat` path as needed):

```powershell
# 1. Create project and build the default MAX profile (~1.5 hours)
D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\build.tcl -tclargs MAX

# For lower thermal load, use BALANCED (250 MHz) or SAFE (200 MHz):
# D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\build.tcl -tclargs BALANCED
```

The resulting bitstream is written to `bitstreams/grape_pcie_top.bit`, with utilization and timing reports saved under `reports/`.

**Helper Scripts**:
- **Resume Implementation**: If Windows occasionally aborts during MIG PHY generation, clear `%TEMP%` and resume with:
  ```powershell
  D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\resume_impl.tcl
  ```
- **Incremental Rebuild** (invalidates affected OOC runs after RTL edits and re-implements):
  ```powershell
  D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\rebuild.tcl
  ```

---

### 4.3 Programming the Board & PCIe Enumeration

1. Seat the Jingnengguan XCKU5PMini in a PCIe slot, connect the JTAG programmer, and verify auxiliary power.
2. Program the bitstream over JTAG:
   ```powershell
   D:\Xilinx\Vivado\2024.2\bin\vivado.bat -mode batch -source scripts\program.tcl
   ```
3. **Re-enumerate PCIe**: Windows does not automatically enumerate a newly hot-loaded PCIe endpoint after JTAG programming. Perform a **warm reboot (Restart, not full power-off)** of Windows, or try `pnputil /scan-devices` in an elevated PowerShell prompt. After reboot, confirm the Xilinx XDMA device appears healthy in Device Manager.

---

### 4.4 Offline Verification & Board Self-Test

#### (1) Offline RTL Lint & C++ LNS Verification (Optional)

```powershell
# Static RTL structural checks
python verif\lint_rtl.py

# Build and run bit-accurate C++ LNS unit and core verification
g++ -O2 -std=c++17 verif\verify_lns_units.cpp -o verif\verify_lns_units.exe
verif\verify_lns_units.exe
g++ -O2 -std=c++17 verif\verify_nba_core.cpp -o verif\verify_nba_core.exe
verif\verify_nba_core.exe
```

#### (2) Quick On-Silicon Self-Test (`GrapeHost.exe`)

`GrapeHost.cs` reads board CSRs (`ID`, `VER`, `STATUS`, `CAP`), runs an FP64 physics accuracy check, and benchmarks the requested particle count:

```powershell
powershell -ExecutionPolicy Bypass -File sw\GrapeHost\build_sw.ps1
sw\GrapeHost\GrapeHost.exe 16384
```

Expected output includes `ID=0x47525035`, `VER=0x00010000`, `DMA Checksum: EXACT MATCH`, and `PHYSICS CHECK: PASS`.

---

### 4.5 Running Simulations with `GrapeSim.exe`

`GrapeSim.cs` is the full collisionless $N$-body simulation host featuring DKD Leapfrog integration, two-component Plummer initial conditions, automatic 65,536-particle J-chunking, dual-CRC32 binary snapshots/checkpoints, and a reference CPU FP64 backend.

#### (1) Build `GrapeSim.exe`

```powershell
powershell -ExecutionPolicy Bypass -File sw\GrapeHost\build_sim.ps1
```

#### (2) Accuracy Verification & Multi-Scale Benchmarks

```powershell
# Plummer N=2,048 FP64 check + 16K throughput benchmark
sw\GrapeHost\GrapeSim.exe --verify --benchmark 16384

# 64K / 128K / 256K scaling benchmarks (auto J-chunking for N > 65,536)
sw\GrapeHost\GrapeSim.exe --benchmark 65536
sw\GrapeHost\GrapeSim.exe --benchmark 131072
sw\GrapeHost\GrapeSim.exe --benchmark 262144
```

#### (3) INI-Driven Runs & Atomic Checkpointing

Four ready-to-use two-component cold-collapse configurations are provided in `configs/` (`collapse_4k_fast.ini`, `collapse_8k_long.ini`, `collapse_64k_ultra.ini`, `collapse_128k_mega.ini`):

```powershell
# Fast 4K validation run (~1 minute)
sw\GrapeHost\GrapeSim.exe --config configs\collapse_4k_fast.ini

# 64K two-component core collapse (6,000 steps, ~23 minutes)
sw\GrapeHost\GrapeSim.exe --config configs\collapse_64k_ultra.ini

# Override INI parameters from the CLI (e.g. extend t_end to 120.0)
sw\GrapeHost\GrapeSim.exe --config configs\collapse_64k_ultra.ini --override simulation.t_end=120.0

# Resume atomically from a binary checkpoint
sw\GrapeHost\GrapeSim.exe --restart out\collapse_64k_ultra\collapse64k_latest.bin

# Run the same configuration on the reference CPU FP64 backend (small N recommended)
sw\GrapeHost\GrapeSim.exe --config configs\collapse_4k_fast.ini --backend cpu
```

#### (4) Automated Benchmark, Simulation & Plotting Pipeline

```powershell
powershell -ExecutionPolicy Bypass -File scripts\run_pilot_production.ps1 -Config configs\collapse_64k_ultra.ini
```

This script builds `GrapeSim.exe`, runs the accuracy check and 16K–256K benchmarks, executes the configured collapse simulation, and invokes `scripts/analyze_collapse.py` to produce diagnostic plots and summary bundles.

---

## 5. Repository Structure & Documentation

```text
XCKU5PMini-GRAPE-v1.0/
├── README.md                     # English README (this file)
├── README_CN.md                  # Chinese README
├── LICENSE                       # MIT License
├── bd/                           # Vivado Block Design script (grape_bd.tcl)
├── configs/                      # GrapeSim INI configurations (4K / 8K / 64K / 128K)
├── constrs/                      # Jingnengguan XCKU5PMini pinout & timing XDC (grape.xdc)
├── docs/
│   ├── ARCHITECTURE.md           # Hardware Architecture & LNS Math Guide (EN)
│   ├── ARCHITECTURE_CN.md        # Hardware Architecture & LNS Math Guide (CN)
│   ├── PROTOCOL.md               # Host–FPGA Communication & Binary Format Spec (EN)
│   ├── PROTOCOL_CN.md            # Host–FPGA Communication & Binary Format Spec (CN)
│   ├── XCKU5PMini_GRAPE_v1.0_Technical_Report_EN.pdf  # Full Technical Report (EN)
│   ├── XCKU5PMini_GRAPE_v1.0_Technical_Report_CN.pdf  # Full Technical Report (CN)
│   └── images/
│       └── IMG_20261121_165633.jpg
├── rtl/                          # Verilog RTL sources (LNS pipe, array, AXI DMA, top)
├── scripts/                      # Vivado build/program TCL, pilot runner & analysis scripts
├── sim/                          # Verilog Testbench (tb_grape_top.v)
├── sw/
│   ├── GrapeHost/                # C# host tools (GrapeHost.cs / GrapeSim.cs) & build scripts
│   └── grape_golden.py           # Python golden reference model
└── verif/                        # RTL linter, AXI fuzzer & C++ LNS verification suite
```

---

## 6. Credits & License

This project was planned and supervised by **Resbi**, and engineered and implemented by **Gemini Neon**.

Released under the [MIT License](LICENSE).
