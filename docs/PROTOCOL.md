# XCKU5PMini-GRAPE-v1.0 Host–FPGA Communication & Binary Protocol Specification

**English** | [简体中文](PROTOCOL_CN.md)

This document specifies the PCIe XDMA transport interface, BAR0 AXI4-Lite Control/Status Register (CSR) map, onboard DDR4 memory layout, binary particle/result packing formats, hardware XOR-16 checksum verification, and binary snapshot/checkpoint file formats used by `GrapeHost.cs` and `GrapeSim.cs`.

---

## 1. Windows XDMA Device Access Rules

The host enumerates the Xilinx XDMA device interface class via Windows SetupAPI (GUID: `{74c7e4a9-6d5d-4a70-bc0d-20691dff9e9d}`) to obtain `basePath`, then opens three endpoint-specific handles:

| Device Path Suffix | Access Mode | Purpose |
| :--- | :--- | :--- |
| `basePath + "\user"` | Read / Write (`GENERIC_READ \| GENERIC_WRITE`) | PCIe BAR0 AXI4-Lite CSR access (32-bit word-aligned reads/writes) |
| `basePath + "\h2c_0"` | Write-Only (`GENERIC_WRITE`) | Host-to-Card DMA channel writing particle buffers to 1 GB DDR4 |
| `basePath + "\c2h_0"` | Read-Only (`GENERIC_READ`) | Card-to-Host DMA channel reading acceleration/potential results from DDR4 |

> [!CAUTION]
> **NEVER open the unsuffixed `basePath` directly!**
> Under the Windows `XDMA.sys 2017.4` driver, calling `CreateFile(basePath, ...)` on the bare root device path triggers a kernel bugcheck (`BSOD 0x3B`). All host software must open `\user`, `\h2c_0`, and `\c2h_0` explicitly and seek to the target offset via `SetFilePointerEx` before each `ReadFile`/`WriteFile` call.

---

## 2. BAR0 AXI4-Lite CSR Register Map

All registers are 32-bit little-endian, word-aligned (`s_axi_araddr[7:2]` / `s_axi_awaddr[7:2]`). The AXI4-Lite slave supports independent `AW` and `W` beat arrival.

| Offset | Name | Access | Reset Value / Description |
| :--- | :--- | :--- | :--- |
| `0x00` | `ID` | R | Fixed magic `0x47525035` (ASCII `"GRP5"`) |
| `0x04` | `VERSION` | R | Hardware version `0x00010000` (v1.0) |
| `0x08` | `SCRATCH` | R/W | 32-bit scratchpad register for BAR0 connectivity verification |
| `0x0C` | `STATUS` | R | Engine status flags and error code (bitfields in §2.1) |
| `0x10` | `LED` | R/W | `bit[0]`: Onboard LED XOR toggle (`r_led_xor`) |
| `0x14` | `IRQ` | R/W | Write: `bit[0]` software trigger pulse, `bit[1]` completion IRQ enable (`r_irq_en`); Read: `{30'd0, r_irq_en, r_irq_req}` |
| `0x18` | `UPTIME_MS` | R | Free-running millisecond counter in the 300 MHz compute domain (wraps at 32-bit) |
| `0x1C` | `IRQ_COUNT` | R | Total MSI-X interrupts acknowledged by host |
| `0x20` | `CTRL` | W | `bit[0]`: single-cycle `START` pulse; `bit[1]`: single-cycle clean `ABORT` pulse |
| `0x24` | `N_I` | R/W | Number of target ($i$) particles, $N_I \ge 1$ |
| `0x28` | `N_J` | R/W | Number of source ($j$) particles in this chunk, $1 \le N_J \le 65{,}536$ |
| `0x2C` | `DDR_I_BASE` | R/W | Starting byte address of $i$-particle array in DDR4 (must be 16-byte aligned) |
| `0x30` | `DDR_J_BASE` | R/W | Starting byte address of $j$-particle array in DDR4 (must be 16-byte aligned) |
| `0x34` | `DDR_OUT_BASE` | R/W | Starting byte address of output array in DDR4 (must be 16-byte aligned) |
| `0x38` | `EPS2_LOG` | R/W | `bit[15:0]`: LNS encoding `{1'b1, Q7.8}` of $\log_2(\epsilon_{\text{int}}^2)$ |
| `0x3C` | `SCALE_SHIFT` | R/W | `bit[5:0]`: Log2Fix fixed-point scale shift $S_{\text{shift}} \in [0, 63]$ |
| `0x40` | `BEATS_WR` | R | `bit[23:0]`: Committed 128-bit AXI write beats in the last writeback batch |
| `0x44` | `CHECKSUM` | R | `bit[15:0]`: Live hardware XOR-16 checksum over the last writeback batch |
| `0x48` | `CYCLES_LO` | R | Lower 32 bits of the 64-bit hardware cycle counter (300 MHz domain) |
| `0x4C` | `CYCLES_HI` | R | Upper 32 bits of the 64-bit hardware cycle counter |
| `0x50` | `CAP` | R | Read-only capability word: `{PROFILE_ID[7:0], FREQ_MHZ[7:0], VMP_WAYS[7:0], NUM_PIPES[7:0]}` |

### 2.1 `STATUS` (`0x0C`) Bitfields & Error Codes

| Bits | Name | Description |
| :--- | :--- | :--- |
| `bit[0]` | `DONE` | `1` when the current run has completed (cleared on new `START` or reset) |
| `bit[1]` | `BUSY` | `1` while the compute FSM is active |
| `bit[2]` | `LNK_UP` | PCIe link-up status (2-FF synced from `user_lnk_up`) |
| `bit[3]` | `DDR_CALIB` | DDR4 MIG calibration complete (2-FF synced from `c0_init_calib_complete`) |
| `bit[4]` | `DMA_WR_BUSY` | AXI4 write DMA engine busy flag |
| `bit[5]` | `DMA_ERR` | Sticky AXI4 read/write bus error (`RRESP/BRESP != 2'b00`) |
| `bit[7:6]` | `RESERVED` | Reserved, reads as `0` |
| `bit[15:8]` | `ERR_CODE` | `0` = OK; `1` = invalid parameter; `2` = AXI DMA bus error; `3` = busy conflict; `4` = DDR not calibrated; `5` = user ABORT |

---

## 3. DDR4 Memory Map & Binary Packing Formats

### 3.1 Onboard 1 GB DDR4 Address Map (`GrapeSim.cs`)

| Region | Base Address | Max Capacity | Purpose |
| :--- | :--- | :--- | :--- |
| **J-Chunk Buffer** | `0x0000_0000` | 1 MB ($65{,}536 \times 16\text{ B}$) | Current source ($j$-particle) chunk |
| **I-Particle Buffer** | `0x0100_0000` | 256 MB (up to $16\text{M} \times 16\text{ B}$) | Full target ($i$-particle) array |
| **Output Buffer** | `0x1200_0000` | 512 MB (up to $16\text{M} \times 32\text{ B}$) | Hardware acceleration and potential output array |

### 3.2 Input Particle Record (16 Bytes / Particle, Little-Endian)

Each particle occupies one 128-bit AXI beat:

| Byte Offset | Width | Type | Definition & Quantization |
| :--- | :--- | :--- | :--- |
| `0..3` | 32-bit | `int32` / `uint32` | COM-centered fixed-point $X = \operatorname{round}((x - c_x) \cdot 2^{p_x})$ |
| `4..7` | 32-bit | `int32` / `uint32` | COM-centered fixed-point $Y = \operatorname{round}((y - c_y) \cdot 2^{p_x})$ |
| `8..11` | 32-bit | `int32` / `uint32` | COM-centered fixed-point $Z = \operatorname{round}((z - c_z) \cdot 2^{p_x})$ |
| `12..13` | 16-bit | `uint16` | Source mass log $L(m_j) = \operatorname{round}\!\left((\log_2 m_j + 2p_x) \cdot 256\right)$ (Q7.8) |
| `14..15` | 16-bit | `uint16` | Reserved padding (`0x0000`) |

Here $b = \lceil \log_2(\max(L_{\text{box}}, 16)) \rceil$ and $p_x = 32 - b$ (for default $L_{\text{box}}=64$, $p_x=26$ and $2p_x=52$). Softening register `EPS2_LOG` is encoded as:

$$\text{EPS2\_LOG} = \texttt{0x8000} \;\big|\; \left(\operatorname{round}\!\left(256 \cdot \log_2\!\left(\max((\epsilon \cdot 2^{p_x})^2,\, 1)\right)\right) \mathbin{\&} \texttt{0x7FFF}\right)$$

When `gravity.scale_shift = 0`, the host automatically selects an overflow-safe shift:

$$S_{\text{shift}} = \operatorname{clamp}\!\left(18 + \operatorname{round}\!\left(\log_2\!\frac{\max(N, 1024)}{1024}\right),\; 20,\; 28\right)$$

### 3.3 Output Force & Potential Record (32 Bytes / Particle, Little-Endian)

Each target particle occupies two 128-bit AXI beats (four signed 64-bit integers):

| Byte Offset | Width | Type | Physical Dequantization |
| :--- | :--- | :--- | :--- |
| `0..7` | 64-bit | `int64` | $a_x = F_{x,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `8..15` | 64-bit | `int64` | $a_y = F_{y,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `16..23` | 64-bit | `int64` | $a_z = F_{z,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `24..31` | 64-bit | `int64` | $\phi = \Phi_{\text{hw}} \cdot 2^{-(S_{\text{shift}} + p_x)}$ |

---

## 4. Execution Sequence & Hardware Checksum Verification

### 4.1 Automatic J-Chunked Host–FPGA Transaction Sequence

For $N > 65{,}536$, the host partitions the source particles into $K = \lceil N / 65{,}536 \rceil$ disjoint chunks and accumulates partial accelerations and potentials in FP64 on the host:

```mermaid
sequenceDiagram
    participant H as Host (GrapeSim / GrapeHost)
    participant U as XDMA \user (BAR0 CSR)
    participant D as XDMA \h2c_0 & \c2h_0 (DDR4)
    participant F as FPGA Compute Core (grape_top)

    H->>U: Read 0x00(ID), 0x04(VER), 0x0C(STATUS), 0x50(CAP)
    H->>D: H2C write all N i-particles → 0x0100_0000
    loop For each J-Chunk (jOff = 0; jOff < N; jOff += 65536)
        H->>D: H2C write jCnt j-particles → 0x0000_0000
        H->>U: Write 0x24(N_I), 0x28(jCnt), 0x2C..0x34(bases), 0x38(EPS2), 0x3C(SHIFT)
        H->>U: Dummy read 0x0C(STATUS) (settles 2-cycle r_param_bad check)
        H->>U: Write 0x20(CTRL) = 0x1 (START)
        U->>F: Execute LOAD_J → Batch Loop (LOAD_I / RUN / DRAIN / WB)
        loop Poll STATUS (or await MSI-X)
            H->>U: Read 0x0C(STATUS)
            Note over H: Abort if ERR_CODE != 0; exit loop when DONE == 1
        end
        H->>U: Read 0x48/0x4C(CYCLES), 0x44(CHECKSUM)
        H->>D: C2H read N × 32B results ← 0x1200_0000
        H->>H: Compute Last-Batch XOR-16 & compare against HW CHECKSUM
        H->>H: Dequantize and accumulate into FP64 (Ax, Ay, Az, Phi)
    end
```

### 4.2 Real-Time Last-Batch XOR-16 DMA Checksum

`grape_axi_dma.v` clears `wr_checksum` at the start of each write burst sequence and folds every committed 128-bit beat via 8-way 16-bit XOR (`beat[15:0] ^ beat[31:16] ^ ... ^ beat[127:112]`). Because `grape_top.v` issues one write sequence per `BATCH_I = NUM_PIPES × VMP_WAYS` (default 512) batch, register `0x44` holds the XOR-16 checksum of the **final writeback batch** upon completion.

To verify integrity on the host:
1. Compute the starting particle index of the final batch: `lastOff = ((N - 1) / BATCH_I) * BATCH_I`.
2. XOR all little-endian `uint16` words across byte range `[lastOff * 32, N * 32)` in the C2H output buffer.
3. Compare against `ReadReg(0x44) & 0xFFFF`.

---

## 5. Binary Snapshot & Checkpoint Format (`GRPSNAP1` / `GRPCHKP1`)

`GrapeSim.cs` writes snapshots and atomic checkpoints using a fixed **160-byte little-endian header + dual IEEE CRC32** (header CRC + payload CRC):

| Offset (Bytes) | Size | Field | Description |
| :--- | :--- | :--- | :--- |
| `0..7` | 8 B | `Magic` | ASCII `"GRPSNAP1"` (snapshot) or `"GRPCHKP1"` (checkpoint) |
| `8..11` | 4 B | `EndianMark` | Fixed `0x01020304` endianness verification marker |
| `12..15` | 4 B | `Flags` | `bit[0]`: includes acceleration payload (24 B/p); `bit[1]`: includes potential payload (8 B/p) |
| `16..19` | 4 B | `ConfigCrc` | CRC32 fingerprint of normalized INI configuration |
| `20..27` | 8 B | `Step` | Current integration step (`uint64`) |
| `28..35` | 8 B | `Time` | Current dynamical time $t$ (`float64`) |
| `36..43` | 8 B | `Dt` | Timestep $\Delta t$ (`float64`) |
| `44..51` | 8 B | `N` | Particle count (`uint64`) |
| `52..59` | 8 B | `WallMs` | Cumulative wall-clock time in ms (`uint64`) |
| `60..67` | 8 B | `ETotal` | Total system energy (`float64`) |
| `68..91` | 24 B | `L[3]` | Total angular momentum vector $(L_x, L_y, L_z)$ (3×`float64`) |
| `92..123` | 32 B | `Rng[4]` | Full xoshiro256** PRNG state (4×`uint64`) |
| `124..127` | 4 B | `PipesVmp` | Hardware array geometry word |
| `128..131` | 4 B | `FreqMhz` | Hardware compute frequency (MHz) |
| `132..139` | 8 B | `TotalFpgaCycles` | Cumulative FPGA cycle count (`uint64`) |
| `140..151` | 12 B | `Reserved` | Reserved (zero-filled) |
| `152..155` | 4 B | `PayloadCrc32` | IEEE CRC32 over all payload bytes |
| `156..159` | 4 B | `HeaderCrc32` | IEEE CRC32 over header bytes `0..155` |

**Payload Layout** (contiguous Struct-of-Arrays immediately following byte 159):
- Core payload (65 B/particle): `X[N]`, `Y[N]`, `Z[N]`, `Vx[N]`, `Vy[N]`, `Vz[N]`, `Mass[N]` (`float64`), `Id[N]` (`uint64`), `Type[N]` (`uint8`).
- Optional acceleration payload (`Flags & 1`, 24 B/particle): `Ax[N]`, `Ay[N]`, `Az[N]` (`float64`).
- Optional potential payload (`Flags & 2`, 8 B/particle): `Phi[N]` (`float64`).
