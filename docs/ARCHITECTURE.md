# XCKU5PMini-GRAPE-v1.0 Hardware Architecture & Mathematical Design Guide

**English** | [简体中文](ARCHITECTURE_CN.md)

This document details the gravitational physics model, 17-bit Logarithmic Number System (LNS) arithmetic, SoC datapath, 19-stage `II=1` pipeline microarchitecture, 8-way Virtual Multiple Pipeline (VMP) zero-hazard proof, and 300 MHz timing-closure techniques used in **XCKU5PMini-GRAPE-v1.0** on the **Jingnengguan (精能冠) XCKU5PMini** (`xcku5p-ffvb676-1-e`).

---

## 1. Physics Model & Power-of-2 Fixed-Point Mapping

### 1.1 Softened Newtonian Direct Summation

For a collisionless self-gravitating system of $N$ particles with Plummer softening length $\epsilon$, the gravitational acceleration $\mathbf{a}_i$ and potential $\phi_i$ acting on target particle $i$ ($i$-particle) due to all source particles $j$ ($j$-particles) are:

```math
\mathbf{a}_i = -G \sum_{j=1,\, j\ne i}^{N} m_j \frac{\mathbf{r}_i - \mathbf{r}_j}{\left(\|\mathbf{r}_i - \mathbf{r}_j\|^2 + \epsilon^2\right)^{3/2}}, \qquad \phi_i = -G \sum_{j=1,\, j\ne i}^{N} \frac{m_j}{\left(\|\mathbf{r}_i - \mathbf{r}_j\|^2 + \epsilon^2\right)^{1/2}}
```

Standard Hénon dimensionless units ($G=1$, total mass $M=\sum m_j = 1$) are used. Let $\Delta\mathbf{r}_{ij} = (\Delta x, \Delta y, \Delta z) = \mathbf{r}_i - \mathbf{r}_j$ and $r_s^2 = \Delta x^2 + \Delta y^2 + \Delta z^2 + \epsilon^2$.

### 1.2 Exact Power-of-2 Fixed-Point Quantization

To maximize dynamic range at minimal bit width without introducing extra dequantization rounding error, the host maps double-precision physical coordinates and masses to fixed-point integers using exact powers of two:

```math
X = \mathrm{round}\left(x \cdot 2^{p_x}\right) \in [-2^{31}, 2^{31}-1], \qquad M_j = \mathrm{round}\left(m_j \cdot 2^{p_m}\right)
```

With the default box length $L_{\text{box}} = 64.0$, the host sets $p_x = 26$ and $p_m = 2p_x = 52$. This yields a spatial resolution of $2^{-26} \approx 1.49 \times 10^{-8}$ Hénon units and satisfies $m_{\text{scale}} / x_{\text{scale}}^2 = 2^{52} / (2^{26})^2 = 1$, so acceleration dequantization reduces to a pure exponent shift $2^{-S_{\mathrm{shift}}}$ and potential dequantization reduces to $2^{-(S_{\mathrm{shift}}+p_x)}$. Stage S1 performs modulo-$2^{32}$ two's-complement subtraction, natively supporting periodic boundary wrapping (or open boundaries when $L_{\text{box}}$ is much larger than the cluster radius and coordinates are COM-centered).

---

## 2. 17-bit Logarithmic Number System (LNS) Arithmetic

### 2.1 Format & Unbiased Fix2Log (`rtl/grape_fix2log.v`)

Following the classic GRAPE-5 concept, the compute pipeline converts the multiplications, inverse square root, and divisions in $r_s^{-3/2}$ into additions, subtractions, and shifts in the log domain. Internally, values use a 17-bit LNS representation:

```math
\mathcal{L}(x) = \left\{\,\underbrace{s}_{1\text{b}},\; \underbrace{nz}_{1\text{b}},\; \underbrace{e[6:0]}_{7\text{b}},\; \underbrace{m[7:0]}_{8\text{b}}\,\right\}, \qquad |x| = \begin{cases} 0, & nz = 0, \\ 2^{\,e + m/256}, & nz = 1. \end{cases}
```

The unsigned log magnitude $L = e + m/256$ is stored in **Q7.8** format (7-bit integer exponent $e$, 8-bit fractional mantissa $m$). For any non-zero 32-bit displacement $\Delta x$, a Leading One Detector (LOD) finds $k = \lfloor \log_2 |\Delta x| \rfloor \in [0, 30]$, a barrel shifter normalizes $|\Delta x|$, and the 8 bits immediately following the leading one index a 256×8-bit unbiased LUT in `RAMB18E2`:

```math
\mathrm{LUT}_{\text{f2l}}[u] = \mathrm{round}\left(256 \cdot \log_2\left(1 + \frac{u + 0.5}{256}\right)\right)
```

The $+0.5$ midpoint offset eliminates systematic negative truncation bias, reducing single-conversion RMS relative error to $\sigma_{\text{f2l}} \approx \frac{\ln 2}{\sqrt{12}\cdot 256} \approx 0.078\%$.

### 2.2 Gaussian Log-Adder & $d < 8.0$ Truncation (`rtl/grape_log_add.v`)

Squaring in LNS is an exact 1-bit left shift: $L(\Delta x^2) = 2 L(|\Delta x|) = L(|\Delta x|) \ll 1$. Summing positive terms uses the Gaussian logarithm identity for $A = \log_2 a$, $B = \log_2 b$, $M = \max(A, B)$, and $d = |A - B| \ge 0$:

```math
\log_2(2^A + 2^B) = M + \Phi(d), \qquad \Phi(d) \triangleq \log_2\left(1 + 2^{-d}\right)
```

In Q7.8 format (1 ULP $= 2^{-8}$), once $d \ge 8.0$, $\Phi(d) \le 2^{-8}/\ln 2$ and its relative contribution to the linear sum is below $2^{-8} \approx 0.39\%$. Therefore `rtl/grape_log_add.v` tabulates only $d \in [0, 8.0)$ (11-bit index $d_{\text{idx}} \in [0, 2047]$) in a single 2048×8-bit `RAMB18E2`; whenever `w_diff[14:11] != 4'd0`, the lookup output is masked to $\Phi(d) = 0$. A two-level binary tree (three `grape_log_add` instances) computes $L(r_s^2) = L((\Delta x^2 + \Delta y^2) + (\Delta z^2 + \epsilon^2))$.

### 2.3 Multiplier-Free $-3/2$ Power & Dynamic Log2Fix (`rtl/grape_log2fix.v`)

From $L(r_s^2)$, the force scalar and potential logarithms require only shifts and subtractions:

```math
L_c = L(m_j) - \left(L(r_s^2) + \left(L(r_s^2) \gg 1\right)\right), \qquad L_\phi = L(m_j) - \left(L(r_s^2) \gg 1\right)
```

Component force logarithms are formed by a single addition with SRL-delayed coordinate logs, $L(|f_\alpha|) = L_c + L(|\Delta\alpha|)$ ($\alpha = x, y, z$), with self-interaction ($i=j \iff \Delta x = \Delta y = \Delta z = 0$) explicitly masked to zero.

Stage S6 converts the signed Q8.8 logarithm $L_{\text{in}} = e_s + m/256$ back into a 64-bit two's-complement integer for linear accumulation using the host-configured shift $S_{\text{shift}} \in [0, 63]$:

```math
F_{\mathrm{mag}} = \left\lfloor \mathrm{LUT}_{\text{l2f}}[m] \cdot 2^{\,e_s + S_{\text{shift}} - 9} \right\rfloor, \qquad \mathrm{LUT}_{\text{l2f}}[m] = \mathrm{round}\left(512 \cdot 2^{m/256}\right) \in [512, 1023]
```

$\mathrm{LUT}_{\text{l2f}}$ is a Q1.9 256×10-bit `RAMB18E2` table; the barrel shifter includes underflow zeroing and overflow saturation before conditional 64-bit negation.

---

## 3. System-Level SoC Architecture & Control Flow

```mermaid
flowchart TB
    subgraph PCIE_CLK["XDMA Clock Domain (125 MHz)"]
        XDMA["XDMA PCIe Gen3 x4<br/>M_AXI (128-bit) + M_AXI_LITE (32-bit)"]
        CW["clk_wiz_0 (MMCM)<br/>125 MHz → 300 MHz"]
    end

    subgraph DDR_CLK["MIG DDR4 Domain (100 MHz Ref Osc)"]
        SC["AXI SmartConnect<br/>Async Clock-Domain Bridge"]
        MIG["MIG DDR4 1 GB<br/>MT40A512M16HA-075E"]
    end

    subgraph CMP_CLK["Compute Core Domain (300 MHz · grape_top)"]
        CSR["BAR0 CSR Bank<br/>0x00..0x50 + 2-FF CDC"]
        FSM["Master FSM<br/>IDLE→LOAD_J→LOAD_I→RUN→DRAIN→WB"]
        DMA["grape_axi_dma<br/>128b R/W · 4KB Split<br/>2-entry Skid · XOR-16"]
        JBUF["URAM JBUF<br/>32×URAM288 (1 MB)<br/>65,536 × 128-bit · 3-stage Read"]
        BCAST["2-Level dont_touch Broadcast Tree<br/>Root Reg → 8 Cluster Regs"]
        subgraph ARRAY["grape_pipe_array (8 Clusters × 8 Pipes = 64 Pipes)"]
            C0["Cluster 0 (Pipes 0..7)"]
            C1["Cluster 1..6 (Pipes 8..55)"]
            C7["Cluster 7 (Pipes 56..63)"]
        end
        RDTREE["4-Cycle Pipelined Readout Tree<br/>RAM32M → 8:1 Cluster Mux → Root Mux"]
    end

    XDMA -->|AXI4-Lite| CSR
    XDMA -->|M_AXI| SC
    XDMA -->|125 MHz| CW
    SC <--> MIG
    SC <-->|S01_AXI 128b| DMA
    CSR --> FSM
    FSM --> DMA
    DMA -->|j-particles| JBUF
    DMA -->|i-particles| BCAST
    JBUF --> BCAST
    BCAST --> C0 & C1 & C7
    C0 & C1 & C7 --> RDTREE --> DMA
```

### Master Controller FSM (`rtl/grape_top.v`)

Each hardware run (`CTRL.START = 1`) executes the following sequence:
1. **Parameter Validation**: Two-stage registered check verifying `N_I > 0`, `1 <= N_J <= 65536`, DDR4 calibration (`calib_s1`), and 16-byte address alignment; invalid parameters immediately set `err_code` and assert `DONE`.
2. **`LOAD_J`**: `grape_axi_dma` streams $N_J$ source particles (16 bytes each) from `DDR_J_BASE` into the on-chip 1 MB UltraRAM `JBUF`.
3. **Target Batch Loop** (`BATCH_I = NUM_PIPES × VMP_WAYS = 512` $i$-particles per batch):
   - **`LOAD_I`**: Loads up to 512 $i$-particles from `DDR_I_BASE` into each pipeline's 8-way `RAM32M` context table and clears all 64-bit accumulators.
   - **`RUN`**: Streams all $N_J$ $j$-particles from `JBUF`, holding each $j$-particle for 8 consecutive cycles while `vmp_sel` cycles from `0` to `7`.
   - **`DRAIN`**: Flushes the 19-stage pipeline and broadcast tree latency.
   - **`WB`**: Reads out each valid $i$-particle's 256-bit result (`{fy, fx}` and `{pot, fz}` as two 128-bit beats) through the 4-cycle readout tree to `DDR_OUT_BASE`, updating the live XOR-16 hardware checksum over the final batch.
4. Once all $N_I$ particles complete, the FSM latches the 64-bit cycle counter (`CYCLES_LO/HI`), asserts `STATUS.DONE`, and raises MSI-X if `IRQ.EN = 1`.

---

## 4. 19-Stage II=1 Pipeline & 8-Way VMP Zero-Hazard Proof

### 4.1 Pipeline Microarchitecture (`rtl/grape_lns_pipe.v`)

```mermaid
flowchart LR
    S1["S1 (T+1)<br/>32b PBC Sub<br/>dx, dy, dz<br/>Self-Mask"]
    S2["S2 (T+2..T+4)<br/>3× Fix2Log<br/>LOD+Shift+RAMB18<br/>DOA_REG=1"]
    S3A["S3a (T+5..T+7)<br/>2× LogAdd<br/>L(dx²+dy²)<br/>L(dz²+ε²)"]
    S3B["S3b (T+8..T+10)<br/>1× LogAdd<br/>L(r_s²)"]
    S4["S4 (T+11)<br/>Shift & Sub<br/>L_c = L(m)-1.5L(r²)<br/>L_φ = L(m)-0.5L(r²)"]
    S5["S5 (T+12)<br/>SRL-Aligned Δr<br/>L(f_x,y,z) Sum<br/>Self-Zero"]
    S6["S6 (T+13..T+16)<br/>4× Log2Fix<br/>BRAM→DOA_REG<br/>→Shift→Negate"]
    S7A["S7a (T+17)<br/>Read RAM32M<br/>Low 32-bit"]
    S7B["S7b (T+18)<br/>Low 32b Add/Wr<br/>+ Read High 32b"]
    S7C["S7c (T+19)<br/>High 32b Add<br/>w/ Carry + Wr"]

    S1 --> S2 --> S3A --> S3B --> S4 --> S5 --> S6 --> S7A --> S7B --> S7C
```

| Stage | Latency | Module / Operation | Key Resources & Timing Notes |
| :--- | :--- | :--- | :--- |
| **S1** | `T+1` | 32-bit PBC two's-complement subtraction `dx, dy, dz` + self-mask | 3×32b CARRY8; reads `i_x, i_y, i_z` from `RAM32M` |
| **S2** | `T+2..T+4` | 3× `grape_fix2log` (abs + LOD $\to$ shift $\to$ BRAM) | 3× `RAMB18E2` with `DOA_REG=1` absorbed |
| **S3a** | `T+5..T+7` | 2× `grape_log_add` in parallel for $L(\Delta x^2+\Delta y^2)$ and $L(\Delta z^2+\epsilon^2)$ | 2× `RAMB18E2`; parallel `a-b`/`b-a` avoids dual carry chain |
| **S3b** | `T+8..T+10` | 1× `grape_log_add` combining to $L(r_s^2)$ | 1× `RAMB18E2` |
| **S4** | `T+11` | Compute $L_c$ and $L_\phi$ via shift/sub | 0 DSP, 0 multipliers |
| **S5** | `T+12` | Add SRL-aligned $L(\Delta x,\Delta y,\Delta z)$ to $L_c$; apply self-interaction mask | SRL16E delay matching saves FFs |
| **S6** | `T+13..T+16` | 4× `grape_log2fix` (BRAM $\to$ `DOA_REG=1` $\to$ 64b shift $\to$ conditional negate) | 4× `RAMB18E2` (256×10b Q1.9) |
| **S7a** | `T+17` | Registered `RAM32M` low 32-bit accumulator read | 0 CARRY8 |
| **S7b** | `T+18` | Low 32-bit add + writeback to `RAM32M`; simultaneous high 32-bit read | 1× 32b CARRY8; registers carry-out `c_out` |
| **S7c** | `T+19` | High 32-bit add with carry + writeback to `RAM32M` | 1× 32b CARRY8 |

### 4.2 Formal Guarantee of Zero RAW Hazards with 8-Way VMP

At 300 MHz (3.333 ns period), a single-cycle 64-bit `RAM32M` read-modify-write (8 cascaded CARRY8s + distributed RAM routing) does not meet timing on a `-1` part. Splitting accumulation across S7a $\to$ S7b $\to$ S7c reduces each critical path to 32 bits with a read-after-write (RAW) dependency window of:

```math
L_{\text{RAW}} = 2\text{ cycles}
```

Because each physical pipeline time-multiplexes $V = 8$ virtual target particles (`vmp_sel` $= 0,1,\dots,7$, holding each $j$-particle for 8 cycles), the revisit interval for any given `vmp_id` is:

```math
T_{\text{revisit}} = 8\text{ cycles} > L_{\text{RAW}} = 2\text{ cycles}
```

This guarantees **zero RAW hazards with zero forwarding muxes and zero pipeline bubbles**, while enlarging the target batch to $64 \times 8 = 512$ particles and amortizing DDR4 writeback overhead by 8×.

---

## 5. 300 MHz Timing Closure Techniques (`-1` Speed Grade)

1. **Hard `RAMB18E2` Output Register Absorption (`DOA_REG=1`)**: Removing async resets and output muxes from all LNS ROMs allows Vivado to pack the second pipeline register into the BRAM primitive, lowering $T_{\text{cko}}$ to ~0.24 ns.
2. **Parallel Difference Subtraction**: `grape_log_add.v` computes `a - b` and `b - a` concurrently in Stage 1 and selects the positive magnitude via the sign bit, avoiding a compare-then-subtract dual carry chain.
3. **Explicit Two-Level `dont_touch` Broadcast Tree & 4-Cycle Readout Tree**: The 64 pipelines are partitioned into 8 clusters; all global signals (`j_valid`, `vmp_sel`, `j_x/y/z/mass`, `acc_clr`, `eps2_log`, `scale_shift`, readout addresses) fan out through Root $\to$ 8 Cluster registers $\to$ 8 local pipes.
4. **3-Stage Pipelined UltraRAM Read**: `JBUF` (32×URAM288) uses 3 output pipeline stages to absorb `OREG_A` and cascade registers, paired with 3-cycle prefetch in `grape_top.v`.
5. **Deadlock-Safe AXI4 DMA**: `grape_axi_dma.v` uses a 2-entry write skid buffer (eliminating 50% throughput bubbles), enforces strict 4 KB burst boundary splitting (up to 16 beats = 256 B), and implements clean read-drain / write zero-fill on abort.
6. **Scalar 2-FF CDC & Explicit XDC**: All quasi-static signals crossing between the 125 MHz XDMA and 300 MHz compute domains pass through scalar 2-FF synchronizers (`calib_s0/s1`, `lnk_s0/s1`, `irq_ack_s0/s1`, `ext_s0/s1`, `lock_s0/s1`), with explicit per-pin constraints in `constrs/grape.xdc`.

---

## 6. Vivado 2024.2 Implementation Summary

| Resource / Timing Metric | Measured Usage | Device Total / Target | Utilization / Status |
| :--- | ---: | ---: | :--- |
| **CLB LUTs** (incl. 20,649 LUTRAM/SRL) | 178,497 | 216,960 | **82.27%** |
| **CLB Registers (FF)** | 167,876 | 433,920 | 38.69% |
| **Block RAM Tiles** (75 R36 + 385 R18) | 267.5 | 480 | 55.73% |
| **UltraRAM (URAM288)** | 32 | 64 | 50.00% |
| **DSP48E2** | 3 | 1,824 | 0.16% |
| **CARRY8** | 9,026 | 27,120 | 33.28% |
| **Routable Nets** | 322,482 | 322,482 | **0 Routing Errors** |
| **Setup / Hold Slack (300 MHz)** | +0.072 ns / +0.010 ns | 3.333 ns | **MET (0 violations / 550,633 endpoints)** |

The worst setup path (`WNS = +0.072 ns`) lies in the Cluster 7 readout mux and has only 2 logic levels (`0.362 ns` logic = 10.94%, `2.946 ns` route = 89.06%), confirming that 64 pipes @ 300 MHz sits right at the routing congestion knee of `xcku5p-ffvb676-1-e`. For cross-platform benchmarks (V100-SXM2, 24-core CPU) and the 64K 60,000-step core-collapse physics analysis, see the full Technical Report PDF in `docs/`.
