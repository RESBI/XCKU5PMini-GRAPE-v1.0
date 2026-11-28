# XCKU5PMini-GRAPE-v1.0 软件通讯与数据协议规范

[English](PROTOCOL.md) | **简体中文**

本文档定义主机软件（`GrapeHost.cs` / `GrapeSim.cs`）与 **XCKU5PMini-GRAPE-v1.0** FPGA 硬件之间的 PCIe XDMA 传输接口、BAR0 AXI4-Lite 控制状态寄存器（CSR）映射、DDR4 内存布局、粒子与力学结果二进制打包格式、硬件校验和算法，以及上位机二进制快照/断点文件格式。

---

## 1. Windows XDMA 设备访问规范

主机通过 Windows SetupAPI 枚举 Xilinx XDMA 设备接口类（GUID: `{74c7e4a9-6d5d-4a70-bc0d-20691dff9e9d}`），获取设备基础路径 `basePath` 后，按端点功能分别打开以下三个句柄：

| 设备路径后缀 | 访问权限 | 用途说明 |
| :--- | :--- | :--- |
| `basePath + "\user"` | 读 / 写 (`GENERIC_READ \| GENERIC_WRITE`) | 访问 PCIe BAR0 AXI4-Lite 控制状态寄存器（32-bit 对齐读写） |
| `basePath + "\h2c_0"` | 只写 (`GENERIC_WRITE`) | Host-to-Card DMA 通道，向板载 1 GB DDR4 写入粒子数据 |
| `basePath + "\c2h_0"` | 只读 (`GENERIC_READ`) | Card-to-Host DMA 通道，从板载 1 GB DDR4 读回引力与势能结果 |

> [!CAUTION]
> **严禁直接打开无后缀的 `basePath`！**
> 在 Windows `XDMA.sys 2017.4` 驱动下，调用 `CreateFile(basePath, ...)` 打开无后缀根设备路径会直接触发系统蓝屏（`BSOD 0x3B`）。所有主机实现必须严格使用 `\user`、`\h2c_0`、`\c2h_0` 子路径，并在读写前通过 `SetFilePointerEx` 设定目标偏移地址。

---

## 2. BAR0 AXI4-Lite 寄存器映射表（CSR）

所有寄存器均为 32-bit 小端（Little-Endian），字对齐访问（`s_axi_araddr[7:2]` / `s_axi_awaddr[7:2]`），写通道支持 `AW` 与 `W` 分拍到达。

| 偏移地址 | 名称 | 权限 | 复位值 / 说明 |
| :--- | :--- | :--- | :--- |
| `0x00` | `ID` | R | 固定魔数 `0x47525035`（ASCII `"GRP5"`） |
| `0x04` | `VERSION` | R | 硬件版本号 `0x00010000`（v1.0） |
| `0x08` | `SCRATCH` | R/W | 32-bit 通用测试寄存器，用于验证 BAR0 读写连通性 |
| `0x0C` | `STATUS` | R | 运行状态与错误码（位域定义见 §2.1） |
| `0x10` | `LED` | R/W | `bit[0]`：板载 LED 翻转控制位（`r_led_xor`） |
| `0x14` | `IRQ` | R/W | 写：`bit[0]` 软件触发脉冲，`bit[1]` 完成中断使能（`r_irq_en`）；读：`{30'd0, r_irq_en, r_irq_req}` |
| `0x18` | `UPTIME_MS` | R | 300 MHz 计算域毫秒级运行计时器（32-bit 回绕） |
| `0x1C` | `IRQ_COUNT` | R | 已获主机应答的 MSI-X 中断累计次数 |
| `0x20` | `CTRL` | W | `bit[0]`：`START` 单拍启动脉冲；`bit[1]`：`ABORT` 单拍安全中止脉冲 |
| `0x24` | `N_I` | R/W | 目标粒子（$i$-particle）总数 $N_I \ge 1$ |
| `0x28` | `N_J` | R/W | 本次计算源粒子（$j$-particle）数，$1 \le N_J \le 65{,}536$ |
| `0x2C` | `DDR_I_BASE` | R/W | $i$-particle 数组在板载 DDR4 中的起始字节地址（必须 16 字节对齐） |
| `0x30` | `DDR_J_BASE` | R/W | $j$-particle 数组在板载 DDR4 中的起始字节地址（必须 16 字节对齐） |
| `0x34` | `DDR_OUT_BASE` | R/W | 输出结果数组在板载 DDR4 中的起始字节地址（必须 16 字节对齐） |
| `0x38` | `EPS2_LOG` | R/W | `bit[15:0]`：软化平方距离的 LNS 编码 `{1'b1, Q7.8}`，即 $\log_2(\epsilon_{\text{int}}^2)$ |
| `0x3C` | `SCALE_SHIFT` | R/W | `bit[5:0]`：Log2Fix 定点缩放移位量 $S_{\text{shift}} \in [0, 63]$ |
| `0x40` | `BEATS_WR` | R | `bit[23:0]`：最后一批写回已提交的 128-bit AXI beat 计数 |
| `0x44` | `CHECKSUM` | R | `bit[15:0]`：最后一批写回数据的硬件实时 XOR-16 校验和 |
| `0x48` | `CYCLES_LO` | R | 64-bit 硬件计算周期计数器的低 32 位（300 MHz 时钟域） |
| `0x4C` | `CYCLES_HI` | R | 64-bit 硬件计算周期计数器的高 32 位 |
| `0x50` | `CAP` | R | 硬件能力只读字：`{PROFILE_ID[7:0], FREQ_MHZ[7:0], VMP_WAYS[7:0], NUM_PIPES[7:0]}` |

### 2.1 `STATUS`（`0x0C`）位域与错误码

| 位域 | 名称 | 说明 |
| :--- | :--- | :--- |
| `bit[0]` | `DONE` | `1` 表示本次计算完成（新启动或复位时清零） |
| `bit[1]` | `BUSY` | `1` 表示计算引擎正在运行 |
| `bit[2]` | `LNK_UP` | PCIe 链路就绪标志（同步自 `user_lnk_up`） |
| `bit[3]` | `DDR_CALIB` | DDR4 MIG 校准完成标志（同步自 `c0_init_calib_complete`） |
| `bit[4]` | `DMA_WR_BUSY` | AXI4 写通道忙标志 |
| `bit[5]` | `DMA_ERR` | AXI4 读/写通道发生非 `OKAY` 响应（`RRESP/BRESP != 2'b00`） |
| `bit[7:6]` | `RESERVED` | 保留，读为 `0` |
| `bit[15:8]` | `ERR_CODE` | `0` = 正常；`1` = 参数非法；`2` = AXI DMA 总线错误；`3` = 忙冲突；`4` = DDR 未校准；`5` = 用户中止（ABORT） |

---

## 3. DDR4 内存布局与数据打包格式

### 3.1 板载 1 GB DDR4 地址规划（`GrapeSim.cs`）

| 区域 | 起始地址 | 最大容量 | 用途 |
| :--- | :--- | :--- | :--- |
| **J-Chunk 源粒子区** | `0x0000_0000` | 1 MB（$65{,}536 \times 16\text{ B}$） | 当前分块的源粒子（$j$-particle）数组 |
| **I-Particle 目标粒子区** | `0x0100_0000` | 256 MB（最高 $16\text{M} \times 16\text{ B}$） | 全部目标粒子（$i$-particle）数组 |
| **Output 结果写回区** | `0x1200_0000` | 512 MB（最高 $16\text{M} \times 32\text{ B}$） | 硬件输出的加速度与势能数组 |

### 3.2 输入粒子格式（16 字节 / 粒子，小端）

每颗粒子占 1 个 128-bit AXI beat：

| 字节偏移 | 位宽 | 类型 | 含义与编码公式 |
| :--- | :--- | :--- | :--- |
| `0..3` | 32-bit | `int32` / `uint32` | 质心居中后的定点坐标 $X = \operatorname{round}((x - c_x) \cdot 2^{p_x})$ |
| `4..7` | 32-bit | `int32` / `uint32` | 质心居中后的定点坐标 $Y = \operatorname{round}((y - c_y) \cdot 2^{p_x})$ |
| `8..11` | 32-bit | `int32` / `uint32` | 质心居中后的定点坐标 $Z = \operatorname{round}((z - c_z) \cdot 2^{p_x})$ |
| `12..13` | 16-bit | `uint16` | 源粒子质量对数编码 $L(m_j) = \operatorname{round}\!\left((\log_2 m_j + 2p_x) \cdot 256\right)$（Q7.8 格式） |
| `14..15` | 16-bit | `uint16` | 保留填充（置 `0x0000`） |

其中盒长指数 $b = \lceil \log_2(\max(L_{\text{box}}, 16)) \rceil$，坐标指数 $p_x = 32 - b$（默认 $L_{\text{box}}=64 \implies p_x=26,\; 2p_x=52$）。软化参数 `EPS2_LOG` 编码为：

$$\text{EPS2\_LOG} = \texttt{0x8000} \;\big|\; \left(\operatorname{round}\!\left(256 \cdot \log_2\!\left(\max((\epsilon \cdot 2^{p_x})^2,\, 1)\right)\right) \mathbin{\&} \texttt{0x7FFF}\right)$$

当配置文件中 `scale_shift = 0` 时，上位机按粒子数自动选取防溢出移位量：

$$S_{\text{shift}} = \operatorname{clamp}\!\left(18 + \operatorname{round}\!\left(\log_2\!\frac{\max(N, 1024)}{1024}\right),\; 20,\; 28\right)$$

### 3.3 输出结果格式（32 字节 / 粒子，小端）

每颗目标粒子占 2 个 128-bit AXI beat（4 个 64-bit 有符号整数）：

| 字节偏移 | 位宽 | 类型 | 物理量反量化还原公式 |
| :--- | :--- | :--- | :--- |
| `0..7` | 64-bit | `int64` | $a_x = F_{x,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `8..15` | 64-bit | `int64` | $a_y = F_{y,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `16..23` | 64-bit | `int64` | $a_z = F_{z,\text{hw}} \cdot 2^{-S_{\text{shift}}}$ |
| `24..31` | 64-bit | `int64` | $\phi = \Phi_{\text{hw}} \cdot 2^{-(S_{\text{shift}} + p_x)}$ |

---

## 4. 完整通信时序与硬件校验协议

### 4.1 自动 J-分块计算交互流程

当 $N > 65{,}536$ 时，主机将源粒子按每块最多 $65{,}536$ 颗切分为 $K = \lceil N / 65{,}536 \rceil$ 个子块，循环提交硬件计算并在主机端以 FP64 累加各子块贡献：

```mermaid
sequenceDiagram
    participant H as 主机 (GrapeSim / GrapeHost)
    participant U as XDMA \user (BAR0 CSR)
    participant D as XDMA \h2c_0 & \c2h_0 (DDR4)
    participant F as FPGA 计算核心 (grape_top)

    H->>U: 读 0x00(ID), 0x04(VER), 0x0C(STATUS), 0x50(CAP)
    H->>D: H2C 写入全部 N 颗 i-particle → 0x0100_0000
    loop 对每个 J-Chunk (jOff = 0; jOff < N; jOff += 65536)
        H->>D: H2C 写入当前 jCnt 颗 j-particle → 0x0000_0000
        H->>U: 写 0x24(N_I), 0x28(jCnt), 0x2C..0x34(基址), 0x38(EPS2), 0x3C(SHIFT)
        H->>U: 读一次 0x0C(STATUS)（确保 2 拍参数校验稳定）
        H->>U: 写 0x20(CTRL) = 0x1 (START)
        U->>F: 启动 LOAD_J → 批循环(LOAD_I/RUN/DRAIN/WB)
        loop 轮询状态（或等待 MSI-X）
            H->>U: 读 0x0C(STATUS)
            Note over H: 若 ERR_CODE != 0 则抛错；若 DONE == 1 则退出轮询
        end
        H->>U: 读 0x48/0x4C(CYCLES), 0x44(CHECKSUM)
        H->>D: C2H 读回 N × 32B 结果 ← 0x1200_0000
        H->>H: 计算最后一批 XOR-16 校验和并与 HW CHECKSUM 比对
        H->>H: 反量化并 FP64 累加到 (Ax, Ay, Az, Phi)
    end
```

### 4.2 实时 XOR-16 DMA 校验和算法

`grape_axi_dma.v` 在每次写突发序列启动时将 16-bit 寄存器 `wr_checksum` 清零，随后对写通道提交的每一个 128-bit beat 执行 8 路 16-bit 异或折叠（`beat[15:0] ^ beat[31:16] ^ ... ^ beat[127:112]`）。因为硬件按 `BATCH_I = NUM_PIPES × VMP_WAYS`（默认 512）分批启动写回，计算结束时寄存器 `0x44` 保存的是**最后一批写回数据**的 XOR-16 校验和。

主机校验算法与硬件严格对应：
1. 计算最后一批的起始粒子索引：`lastOff = ((N - 1) / BATCH_I) * BATCH_I`。
2. 对结果缓冲区字节区间 `[lastOff * 32, N * 32)` 按小端 16-bit 无符号整数逐字异或。
3. 比对结果与 `ReadReg(0x44) & 0xFFFF`，不一致则记为校验失败。

---

## 5. 二进制快照与断点文件格式（`GRPSNAP1` / `GRPCHKP1`）

`GrapeSim.cs` 输出的快照文件（`.bin`）与原子断点文件均采用统一的 **160 字节定长头 + 双 CRC32（头校验 + 载荷校验）** 格式，小端字节序存储：

| 偏移（字节） | 长度 | 字段 | 说明 |
| :--- | :--- | :--- | :--- |
| `0..7` | 8 B | `Magic` | ASCII `"GRPSNAP1"`（快照）或 `"GRPCHKP1"`（断点） |
| `8..11` | 4 B | `EndianMark` | 固定 `0x01020304`，用于校验主机字节序 |
| `12..15` | 4 B | `Flags` | `bit[0]`：含加速度载荷（24 B/粒子）；`bit[1]`：含势能载荷（8 B/粒子） |
| `16..19` | 4 B | `ConfigCrc` | 规范化 INI 配置的 CRC32 指纹 |
| `20..27` | 8 B | `Step` | 当前积分步数（`uint64`） |
| `28..35` | 8 B | `Time` | 当前动力学时间 $t$（`float64`） |
| `36..43` | 8 B | `Dt` | 时间步长 $\Delta t$（`float64`） |
| `44..51` | 8 B | `N` | 粒子总数（`uint64`） |
| `52..59` | 8 B | `WallMs` | 累计挂钟耗时（ms，`uint64`） |
| `60..67` | 8 B | `ETotal` | 系统总能量（`float64`） |
| `68..91` | 24 B | `L[3]` | 总角动量矢量 $(L_x, L_y, L_z)$（3×`float64`） |
| `92..123` | 32 B | `Rng[4]` | xoshiro256** 随机数生成器完整状态（4×`uint64`） |
| `124..127` | 4 B | `PipesVmp` | 硬件阵列规格编码 |
| `128..131` | 4 B | `FreqMhz` | 硬件计算主频（MHz） |
| `132..139` | 8 B | `TotalFpgaCycles` | 累计 FPGA 硬件周期数（`uint64`） |
| `140..151` | 12 B | `Reserved` | 保留字段（置 0） |
| `152..155` | 4 B | `PayloadCrc32` | 后续全部载荷数据的 IEEE CRC32 |
| `156..159` | 4 B | `HeaderCrc32` | 字节 `0..155` 的 IEEE CRC32 |

**载荷顺序**（紧接 160 B 文件头之后，均按结构体数组 SoA 连续排列）：
- 基础载荷（65 B/粒子）：`X[N]`, `Y[N]`, `Z[N]`, `Vx[N]`, `Vy[N]`, `Vz[N]`, `Mass[N]`（均 `float64`），`Id[N]`（`uint64`），`Type[N]`（`uint8`）。
- 可选加速度载荷（当 `Flags & 1` 时，24 B/粒子）：`Ax[N]`, `Ay[N]`, `Az[N]`（`float64`）。
- 可选势能载荷（当 `Flags & 2` 时，8 B/粒子）：`Phi[N]`（`float64`）。
